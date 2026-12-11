from fastapi import APIRouter
from . import cases, discussion, comment_interactions, agreements, activity, conversations, profiles

router = APIRouter()
for module in (cases, discussion, comment_interactions, agreements, activity, conversations, profiles):
    router.include_router(module.router)
