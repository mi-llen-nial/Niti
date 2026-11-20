from fastapi import APIRouter
from . import cases, discussion, agreements, activity, profiles

router = APIRouter()
for module in (cases, discussion, agreements, activity, profiles):
    router.include_router(module.router)
