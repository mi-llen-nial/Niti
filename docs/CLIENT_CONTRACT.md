# Niti API client contract

All routes below relative to `/v1`. JSON snake_case, UUID strings, UTC ISO8601 timestamps. Lists use `{items: [...], next_cursor: string|null, has_more: bool}`. All protected routes use bearer auth. POST creates require `Idempotency-Key` UUID header. Mutations of existing objects require `expected_version` where listed. Empty-success responses are `{ok:true}`.

## Cases

`GET /cases?feed=for_you|cold|complex&category=meeting|old_friends|witnesses|lost&district_id=&status=open|solved&q=&cursor=`
`GET /cases/by-number/{public_number}` resolves a share link to CaseDTO.
`GET /cases/nearby?lat=&lon=&radius_m=1000|2000|5000`, `/cases/map?bbox=west,south,east,north`, `/me/cases`, `/me/followed-cases`.

Map returns a Page plus `truncated: Bool`: bounds span at most 1 degree on each axis, maximum 200 items, no map cursor.

Case response:
```
{id,public_number,category,lost_direction:lost|found|null,lost_kind:item|pet|null,
 author:{id,username,rank}|null,author_display_name,is_mine,is_anonymous,
 city_id,district_id,district_name,story,signs,place_label,occurred_label,
 latitude,longitude,question:string|null,question_version,
 lifecycle:open|solved|closed,moderation_status:published|pending_review|rejected|removed,
 is_complex,version,created_at,published_at,photo_count,comment_count,hint_count,is_followed,distance_m:null|number}
```
`POST /cases`: category, city_id, district_id, story, signs (default empty), place_label, occurred_label, latitude, longitude, question/answer(optional), is_anonymous(default true), lost_direction/lost_kind(optional), adult_search_confirmed and respects_refusal (true required for people).
`PATCH /cases/{id}`: expected_version + changed story/signs/place_label/occurred_label/latitude/longitude/district_id; check_action=keep|replace|remove and question/answer for replace.
Both case writes accept optional `photos`, an ordered list of up to five base64 JPEGs for any category. Each JPEG is at most 192 KiB and 1600 px on its long edge. Omitting `photos` on PATCH preserves the gallery, and an empty array removes it. Authenticated `GET /cases/{id}/photos/{index}` returns `{image}`. Use `?thumbnail=true` for a preview with a long edge of up to 640 px. Both forms enforce case access.
`POST /cases/{id}/close|archive`: expected_version.
`PUT|DELETE /cases/{id}/follow`.

## Discussion and hints

Discussion reads use `GET /cases/{id}/comments` with cursor pagination. Pass `reply_to_id` to page the direct, visible replies to one published comment. `GET /cases/{id}/comments/{comment_id}` opens a visible published comment in its own listing. A shared web link uses `/c/{public_number}?comment={comment_id}` and preserves that target when opening the app.

`POST /cases/{id}/comments` accepts `body`, an optional `reply_to_id` and up to five JPEGs in `photos`. Text or at least one photo is required. `photo_count` is returned in each comment. The photo endpoint is `GET /cases/{id}/comments/{comment_id}/photos/{index}`, with optional `thumbnail=true`. A reply quotes its visible parent's ID, display name and up to 160 characters of text, or «Фото» for a photo-only parent. If the parent becomes unavailable, the child keeps `is_reply:true` and returns `reply_to:null`.

Comment fields include `like_count`, `dislike_count`, `viewer_reaction`, `viewer_saved`, `can_react`, `is_case_author` and the number of visible immediate replies in `reply_count`. `PUT /comments/{id}/reaction` accepts `{"reaction":"like"}` or `{"reaction":null}`. Each user may like a published comment on an open or solved listing. Dislike requests from older clients return HTTP 422 with `reaction_unavailable` and leave the existing reaction unchanged. `dislike_count` remains present and is always `0`; `viewer_reaction` is only `"like"` or `null`. Previously stored dislikes are excluded from counts and viewer state without deleting user data; `like` replaces an old dislike and `null` removes it. Repeating a request preserves its total. Points are awarded separately through the listing owner's helpful action.

`PUT|DELETE /comments/{id}/bookmark` returns the updated comment. `GET /me/saved-comments` pages private `{comment, listing}` entries in reverse save order, with visibility checked on each read.

`PUT /comments/{id}/helpful`: `{expected_version}`. `DELETE /comments/{id}`.
`POST /cases/{id}/hints`: `{source:firsthand|nearby|personal|elsewhere,body,own_contact_confirmed:false}`.
`GET /cases/{id}/hints` owner only; `GET /me/hints`; `GET /hints/{id}`.
Hint `{id,case_id,case_number,body,source,status,review_status,delivery_state,version,created_at,helper:null|{id,username,rank},is_mine,awarded_points}`.
`PUT /hints/{id}/review`: `{expected_version,review:helpful|not_helpful}`.
`PATCH /hints/{id}`: `{expected_version,body,own_contact_confirmed:false}`.
`POST /hints/{id}/invitation` -> `{url,token,expires_at}`. `POST /invitations/resolve` `{token}` -> `{case_id,public_number,token}`.

## Claims / resolution

`POST /cases/{id}/check-answer` `{answer}` -> `{proof,expires_at}`.
`POST /cases/{id}/claims`: `{proof:null|string,desired_contact:true|false,context:"",invitation_token:null|string}`.
`GET /cases/{id}/claims` owner; `GET /me/claims`; `GET /claims/{id}` allowed parties.
Claim `{id,case_id,case_number,status,check_status,desired_contact,context,owner_consent,claimant_consent,claimant:null|{id,username,rank},is_mine,version,created_at,expires_at,chat_id:null|string}`. Claimant profile hidden until chat exists.
`POST /claims/{id}/accept`: `{expected_version,grant_contact:false}`. `/reject|withdraw`: `{expected_version}`.
The owner can accept multiple participants on the same listing in every category. Each accepted claim opens its own contact context after mutual consent. The inbox groups messages by participant pair. A participant-confirmed resolution selects a specific claim and is unique per listing.
`PUT /claims/{id}/consent`: `{expected_version,status:granted|declined|revoked}`.
`POST /cases/{id}/resolution`: `{expected_version:<case version>,outcome:found_contact|found_no_contact|information_received|item_returned|pet_returned,verification_kind:participant_confirmed|author_reported,claim_id:null|UUID,decisive_hint_id:null|UUID}`.
`GET /cases/{id}/resolution`; `POST /resolutions/{id}/confirm|reject|cancel`: `{expected_version:<resolution version>}`.
Resolution `{id,case_id,status,version,outcome,verification_kind,claim_id,decisive_hint_id,owner_confirmed,participant_confirmed,confirmed_at}`. Creating personal/witness/external resolution confirms owner and finalizes when requirements fulfilled; item/pet waits participant.

## Chats / activity

Build 14 groups mutually agreed contacts by participant pair. `GET /conversations?cursor=&limit=` returns one row per pair. Opening any original chat ID with `GET /conversations/{chat_id}` returns the same conversation, its listing contexts, their read/edit cursors, and an optional `compose_chat_id`. The client uses the individual context ID for sending, editing, and acknowledging reads. `GET /conversations/{chat_id}/messages?before=<message UUID>` pages backward across all contexts. `after=<message UUID>` retrieves newer messages. `POST /conversations/{chat_id}/revoke-consent` closes currently open contacts in that conversation using the aggregate `expected_version`.

Hints, claims and related notifications can include a compact, viewer-specific `listing` preview. It includes the public number, category, a short excerpt and place. Clients should handle an absent preview and display an unavailable listing without exposing its contents when access has been withdrawn.

`GET /chats`, `GET /chats/{id}` -> `{id,case_id,case_number,title,status,counterparty:null|{id,username,rank},last_message:null|Message,unread_count,last_read_seq,counterparty_read_seq,last_edit_seq,version}`.
Message `{id,chat_id,sender_id:UUID|null,client_message_id,seq,body,created_at,edit_seq,edited_at,is_mine}`. Deleted author messages immediately use a neutral tombstone with null sender_id.
`GET /chats/{id}/messages?after_seq=&before_seq=&limit=` uses one direction only; `next_cursor` is an unsigned numeric seq to pass as `before_seq` for older history or `after_seq` for new messages (not the signed list cursor). Use `edits_after` on the same route to page through updated messages ordered by their edit sequence. For the first history page, take an edit cursor from chat metadata fetched before that page. Event-driven clients fetch edits only when a message invalidation or changed `last_edit_seq` requires them. Maximum page size 50. `POST` `{body,client_message_id,own_contact_confirmed:false}`.
`GET|PATCH /chats/{id}/messages/{message_id}` returns the current message. PATCH requires the original sender, an open chat, an `Idempotency-Key`, and `{body,expected_edit_seq,own_contact_confirmed:false}`. Existing messages start at edit sequence 0. Successful edits preserve the message ID, send time, ordering and read boundary. Competing edits return `409 message_edit_conflict`. Confirming personal contact details follows the same rules as sending.
`PUT /chats/{id}/read` `{last_read_seq}`. Both read cursors are monotonic. An outgoing message is read when its sequence is at most `counterparty_read_seq`. The client acknowledges visible incoming messages while the conversation is foregrounded. `POST /chats/{id}/revoke-consent` `{expected_version}`.
`GET /notifications`; `{id,type,title,case_id,entity_id,message_id:null|UUID,created_at,read_at}`. `message_id` is present for chat-message notifications only. `GET /notifications/unread-count` -> `{count}`. `PUT /notifications/{id}/read`, `PUT /notifications/read-all`.

## Profile / rankings

`GET /me/progression` -> `{current_rank,rank_key,next_rank,points,confirmed_solved_count,helpful_hint_count,sent_hint_count,reputation:null|int,review_count,progress,remaining,requirements,monthly_title:null|string,badges:[{key,title,earned_at}]}`.
`GET /me/points-ledger`: `{id,amount,reason,case_id,case_number,created_at}`.
`GET /users/{id}/profile`: `{id,username,district_id,rank,points,confirmed_solved_count,helpful_hint_count,reputation,review_count,badges,thanks,monthly_title:null|string}`.
`GET /rankings/districts?city_id=&month=YYYY-MM`: items `{district_id,name,score,place}`.
`GET /rankings/users?district_id=&month=`: items `{user_id,username,score,confirmed_solved_count,place,is_me}`.
`POST /cases/{id}/thanks` `{body,to_user_id}`; `GET /me/thanks`, `GET /thanks/{id}`; `PUT /thanks/{id}/publication-consent` `{status:granted|declined|revoked,expected_version}`; `DELETE /thanks/{id}`.
`PUT /blocks/{user_id}`, `POST /cases/{id}/block-author`, `POST /claims/{id}/block-counterparty`; `GET /me/blocks?cursor=&limit=`; `DELETE /me/blocks/{id}`.

Auth/catalog contract is maintained by backend_core. Reports/staff/deletion contract by root in API.md.

Claim DTO includes `invalidation_reason: String?`: `question_changed`, `case_closed`, `case_solved` or staff invalidation. `claim_invalidated` notification references `entity_id = claim.id`.

Thanks reads share one server access rule. Public profile/direct reads exclude blocked or inactive senders/recipients and require granted publication, published moderation, and a published non-archived case. The sender and recipient can read their private thanks before consent, after declined/revoked consent, and after case hiding; blocking or an inactive party makes it unavailable. DELETE remains available to either party to remove their associated text.


## Foreground realtime (build 20)

`GET /v1/sync/events?city_id=UUID&city_ids=UUID,UUID&case_ids=UUID,UUID&chat_ids=UUID,UUID` is an authenticated `text/event-stream`, using the same Bearer token as REST. Supply the active profile city, optionally up to 5 additional `city_ids` for the visible map area, and up to 20 visible/open case IDs; `chat_ids` accepts up to 10 IDs. Private chat and notification invalidations are delivered to their participants regardless of the active chat list, so the inbox badge stays current. Close the stream in background or on logout; APNs remains the background wake/navigation channel.

Frames:

```text
event: reset
data: {"reason":"connected"}

event: change
data: {"kind":"message","id":"<message UUID>","chat_id":"<context UUID>","conversation_id":"<canonical UUID>","case_id":"<case UUID>","operation":"upsert","last_message_seq":7,"owner_read_seq":4,"claimant_read_seq":6}

event: auth
data: {"code":"session_expired"}
```

- `reset`: `connected`, `reconnected`, `overflow` or `visibility`. Refresh the active snapshot and inbox once. The server subscribes before sending the initial reset, queuing changes that race snapshot reads. There is no durable SSE replay log or `Last-Event-ID` cursor.
- `change.kind`: `case`, `comment`, `message`, `chat`, `notification`, `profile`, `bookmark`. Fields absent for that entity are omitted. `operation` is `upsert`, `remove` or `read`. Comment `id` is the comment ID, including reaction changes. Adding/removing/moderating a reply also invalidates its parent for `reply_count`. Comment visibility and hint-count changes additionally invalidate the case card; private hint contents and IDs are not broadcast. Chat/message events include the underlying `chat_id` and canonical `conversation_id`; read sequences refer to that underlying context. Fetch current REST data only for affected entities. An inaccessible deleted/hidden comment produces a visibility reset. An inaccessible notification may produce `remove` without an ID; resync the inbox. A visibility reset exposes no private entity IDs. Comment bookmark changes use `kind: comment` for the current user; `kind: bookmark` is reserved for saved cases.
- `auth`: `session_expired`, `terms_required`, `account_limited`; the stream closes. Refresh authorization or route to the appropriate account screen. The access JWT expiry also closes idle streams. HTTP `503 sync_unavailable` includes `Retry-After: 5` when the listener cannot connect or subscription limits are reached.
- `: heartbeat` every 20 seconds keeps the transport open. It does not query product data. Commit-only PostgreSQL events invalidate data; no fixed-interval REST refresh is required. Reconnect with bounded exponential backoff and refresh active state on `reset`.

`GET /cases`, `/cases/nearby`, `/me/cases` and `/me/followed-cases` accept optional `ids` (comma-separated UUIDs, maximum 50). All existing ownership, city, search, category, status and geographic filters still apply. Request `limit=50` for a full batch. Missing IDs mean that a formerly shown row no longer matches or is inaccessible; remove it locally. Keep ordinary pagination independent of these targeted reads.

`GET /conversations/{id}/messages?around=<message UUID>&limit=50` returns a bounded chronological window containing the target, for push navigation. `around`, `before` and `after` are mutually exclusive. `has_more`/`next_cursor` refer to older history, like the normal initial page; fetch newer gaps with `after=<last item ID>`. A target outside this participant pair returns 404, even if its ID exists. Legacy context IDs still resolve the same two-person conversation.

APNs retains `event_id` for existing clients and adds `type`, optional `case_id`, `entity_id` and `message_id`. It contains no message body or private sender identity. Always resolve targets through authenticated REST before displaying content.
