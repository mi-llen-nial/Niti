"""One commit-only PostgreSQL listener per worker, shared by foreground SSE clients."""

import asyncio
import json
import logging
from contextlib import suppress
from dataclasses import dataclass, field
from uuid import UUID

import asyncpg

from app.core.config import settings
from app.db.connection import connection_options

logger = logging.getLogger("findudu.realtime")
CHANNEL = "niti_changes"


def listener_options(raw_url: str):
    url, options = connection_options(raw_url)
    # Neon transaction pooling cannot retain LISTEN. Its direct endpoint uses the
    # same credentials; only this documented hostname suffix is rewritten.
    host = url.host or ""
    if host.endswith(".neon.tech") and "-pooler." in host:
        url = url.set(host=host.replace("-pooler.", ".", 1))
    return url.set(drivername="postgresql").render_as_string(hide_password=False), options


@dataclass(eq=False)
class Subscription:
    user_id: UUID
    city_id: UUID | None
    case_ids: frozenset[UUID]
    chat_ids: frozenset[UUID]
    city_ids: frozenset[UUID] = frozenset()
    queue: asyncio.Queue = field(default_factory=lambda: asyncio.Queue(maxsize=64))

    def interested(self, change):
        users = change.get("users")
        if change.get("visibility"):
            return True  # Deletion/ban can invalidate cached public authors.
        if users is not None:
            return str(self.user_id) in users
        if change.get("table") == "cases":
            cities = {str(city) for city in self.city_ids}
            if self.city_id is not None:
                cities.add(str(self.city_id))
            return (change.get("owner_id") == str(self.user_id)
                    or change.get("city_id") in cities
                    or change.get("previous_city_id") in cities
                    or change.get("id") in {str(x) for x in self.case_ids})
        return change.get("case_id") in {str(x) for x in self.case_ids}

    def put(self, item):
        if self.queue.full():
            while not self.queue.empty():
                self.queue.get_nowait()
            self.queue.put_nowait({"reset": "overflow"})
        else:
            self.queue.put_nowait(item)


class ChangeHub:
    def __init__(self, database_url=None):
        self.database_url = database_url
        self.subscriptions: set[Subscription] = set()
        self.ready = asyncio.Event()
        self.task: asyncio.Task | None = None
        self.connection = None
        self.lock = asyncio.Lock()

    async def subscribe(self, subscription):
        async with self.lock:
            if len(self.subscriptions) >= 512 or sum(s.user_id == subscription.user_id for s in self.subscriptions) >= 4:
                raise ConnectionError("Stream capacity reached")
            self.subscriptions.add(subscription)
            if self.task is None or self.task.done():
                self.task = asyncio.create_task(self._listen())
        try:
            await asyncio.wait_for(self.ready.wait(), timeout=12)
        except BaseException:
            await self.unsubscribe(subscription)
            raise
        return subscription

    async def unsubscribe(self, subscription):
        async with self.lock:
            self.subscriptions.discard(subscription)
            if not self.subscriptions:
                await self.stop()

    async def stop(self):
        task, self.task = self.task, None
        if task:
            task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
        self.ready.clear()

    def received(self, connection, pid, channel, payload):
        try:
            change = json.loads(payload)
        except (TypeError, ValueError):
            return
        if not isinstance(change, dict):
            return
        for subscriber in tuple(self.subscriptions):
            if subscriber.interested(change):
                subscriber.put(change)

    def reset(self, reason):
        for subscriber in tuple(self.subscriptions):
            subscriber.put({"reset": reason})

    async def _listen(self):
        attempt = 0
        connected_before = False
        while self.subscriptions:
            connection = None
            try:
                dsn, options = listener_options(self.database_url or settings.realtime_database_url or settings.database_url)
                connection = await asyncpg.connect(dsn, timeout=10, command_timeout=10, **options)
                self.connection = connection
                disconnected = asyncio.Event()
                connection.add_termination_listener(lambda _: disconnected.set())
                await connection.add_listener(CHANNEL, self.received)
                self.ready.set()
                if connected_before:
                    self.reset("reconnected")
                connected_before = True
                attempt = 0
                await disconnected.wait()
            except asyncio.CancelledError:
                raise
            except (OSError, asyncpg.PostgresError, asyncpg.InterfaceError, TimeoutError, ValueError) as error:
                # Never log connection strings, credentials or event payloads.
                logger.warning("listener_unavailable error=%s", type(error).__name__)
            finally:
                self.ready.clear()
                self.connection = None
                if connection and not connection.is_closed():
                    with suppress(OSError, asyncpg.PostgresError, asyncpg.InterfaceError, TimeoutError):
                        await connection.close(timeout=3)
            attempt += 1
            await asyncio.sleep(min(30, 2 ** min(attempt, 5)))


hub = ChangeHub()
