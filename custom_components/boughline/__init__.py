"""Private dashboard storage and one-time sharing for Boughline."""

import asyncio
import base64
import binascii
import json
import secrets
import time
from uuid import UUID

from aiohttp import web
import voluptuous as vol

from homeassistant.components.http import KEY_HASS_USER, HomeAssistantView
from homeassistant.core import HomeAssistant
from homeassistant.helpers import config_validation as cv
from homeassistant.helpers.storage import Store
from homeassistant.helpers.typing import ConfigType

DOMAIN = "boughline"
CONFIG_SCHEMA = vol.Schema({vol.Optional(DOMAIN): cv.empty_config_schema}, extra=vol.ALLOW_EXTRA)
MAX_BODY = 512 * 1024
SHARE_LIFETIME = 3600


async def async_setup(hass: HomeAssistant, config: ConfigType) -> bool:
    """Load storage before registering the authenticated API."""
    store = Store(hass, 1, DOMAIN, private=True, atomic_writes=True)
    data = await store.async_load()
    if data is None:
        # Keep dashboards and active share codes from installations before the rename.
        legacy_store = Store(hass, 1, "house_panel", private=True, atomic_writes=True)
        data = await legacy_store.async_load()
        if data is not None:
            await store.async_save(data)
    hass.http.register_view(DashboardView(hass, store, data or {"dashboards": {}, "shares": {}}))
    return True


def valid_revision(value):
    """Check the wire format of a revision."""
    try:
        return isinstance(value, str) and str(UUID(value)) == value
    except ValueError:
        return False


def valid_layout(value):
    """Validate the versioned payload envelope. The app owns the layout schema."""
    if not isinstance(value, str):
        return False
    try:
        layout = json.loads(base64.b64decode(value, validate=True))
    except (binascii.Error, ValueError, RecursionError):
        return False
    return isinstance(layout, dict) and isinstance(layout.get("tabs"), list) and bool(layout["tabs"])


async def read_body(request):
    """Bound the request before decoding it."""
    body = bytearray()
    async for chunk in request.content.iter_chunked(16 * 1024):
        body.extend(chunk)
        if len(body) > MAX_BODY:
            raise web.HTTPRequestEntityTooLarge(max_size=MAX_BODY, actual_size=len(body))
    try:
        data = json.loads(body)
    except (ValueError, RecursionError) as err:
        raise web.HTTPBadRequest() from err
    if not isinstance(data, dict):
        raise web.HTTPBadRequest()
    return data


class DashboardView(HomeAssistantView):
    """Read and write layouts using the identity authenticated by Home Assistant."""

    url = "/api/boughline/v1/dashboard"
    name = "api:boughline:dashboard"
    requires_auth = True

    def __init__(self, hass, store, data):
        self.hass = hass
        self.store = store
        self.data = data
        self.lock = asyncio.Lock()

    def response(self, user_id, known_revision=None):
        record = self.data["dashboards"].get(user_id, {})
        revision = record.get("revision")
        return {
            "owner": user_id,
            "revision": revision,
            "layout": record.get("layout") if revision != known_revision else None,
        }

    async def get(self, request):
        """Return the caller's layout only when its revision differs."""
        return self.json(
            self.response(request[KEY_HASS_USER].id, request.query.get("revision")),
            headers={"Cache-Control": "no-store"},
        )

    async def post(self, request):
        """Save, share or redeem a dashboard."""
        user_id = request[KEY_HASS_USER].id
        body = await read_body(request)
        # Home Assistant cancels handlers when clients disconnect. Finish the
        # transaction under the lock even if the client cannot receive its reply.
        return await asyncio.shield(self.hass.async_create_task(self.mutate(user_id, body)))

    async def mutate(self, user_id, body):
        action = body.get("action")
        async with self.lock:
            if action == "save":
                return await self.save_layout(user_id, body)
            if action == "share":
                return await self.create_share(user_id, body)
            if action == "redeem":
                return await self.redeem(user_id, body)
        raise web.HTTPBadRequest()

    async def save_layout(self, user_id, body):
        """Compare and replace a single account's revision."""
        if body.get("owner") != user_id:
            raise web.HTTPForbidden()
        revision, layout = body.get("revision"), body.get("layout")
        base = body.get("base")
        if not valid_revision(revision) or (base is not None and not valid_revision(base)):
            raise web.HTTPBadRequest()
        if not valid_layout(layout):
            raise web.HTTPBadRequest()
        record = self.data["dashboards"].get(user_id, {})
        if record.get("revision") == revision:
            return self.json(self.response(user_id, revision))
        if record.get("revision") != base or base == revision:
            return self.json(self.response(user_id), status_code=409)
        dashboards = {**self.data["dashboards"], user_id: {"revision": revision, "layout": layout}}
        await self.persist({**self.data, "dashboards": dashboards})
        return self.json(self.response(user_id, revision))

    async def create_share(self, user_id, body):
        """Create a one-hour code. Keep one outstanding code per sender."""
        layout = body.get("layout")
        if not valid_layout(layout):
            raise web.HTTPBadRequest()
        now = time.time()
        shares = {
            code: share for code, share in self.data["shares"].items()
            if share["expires"] > now and share["sender"] != user_id
        }
        code = secrets.token_urlsafe(24)
        shares[code] = {"sender": user_id, "expires": now + SHARE_LIFETIME, "layout": layout}
        await self.persist({**self.data, "shares": shares})
        return self.json({"code": code})

    async def redeem(self, user_id, body):
        """Claim for one recipient. Allow that recipient to retry a lost reply."""
        code = body.get("code")
        if not isinstance(code, str) or len(code) != 32:
            raise web.HTTPGone()
        share = self.data["shares"].get(code)
        if share is None or share["expires"] <= time.time() or share.get("recipient") not in (None, user_id):
            raise web.HTTPGone()
        if share.get("recipient") is None:
            shares = {**self.data["shares"], code: {**share, "recipient": user_id}}
            await self.persist({**self.data, "shares": shares})
        return self.json({"layout": share["layout"]})

    async def persist(self, data):
        """Publish the new state only once Home Assistant has saved it."""
        await self.store.async_save(data)
        self.data = data
