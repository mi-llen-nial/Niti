"""Stable notification routing IDs shared by the inbox and APNs transport."""

from uuid import UUID


def message_id(notification):
    if notification.type != "chat_message":
        return None
    try:
        return UUID(notification.source_event)
    except (ValueError, TypeError, AttributeError):
        return None


def route_payload(notification):
    values = {"type": notification.type, "case_id": notification.case_id,
              "entity_id": notification.entity_id, "message_id": message_id(notification)}
    return {key: str(value) for key, value in values.items() if value is not None}
