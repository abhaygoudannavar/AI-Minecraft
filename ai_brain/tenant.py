"""Which player's world a request belongs to.

Behind the Living Pixels cloud gateway every API key is a separate tenant: the gateway sends an
`X-LP-Tenant` header and the brain keeps that tenant's skills, AI player progress and memories
apart from everyone else's. Run locally there is no header and the tenant is "" (the original
single-world behaviour and data folder).
"""

import contextvars
import re

TENANT: contextvars.ContextVar[str] = contextvars.ContextVar("tenant", default="")


def clean(value: str | None) -> str:
    return re.sub(r"[^A-Za-z0-9_-]", "", value or "")[:40]


def current() -> str:
    return TENANT.get()
