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
 is_complex,version,created_at,published_at,comment_count,hint_count,is_followed,distance_m:null|number}
```
`POST /cases`: category, city_id, district_id, story, signs (default empty), place_label, occurred_label, latitude, longitude, question/answer(optional), is_anonymous(default true), lost_direction/lost_kind(optional), adult_search_confirmed and respects_refusal (true required for people).
`PATCH /cases/{id}`: expected_version + changed story/signs/place_label/occurred_label/latitude/longitude/district_id; check_action=keep|replace|remove and question/answer for replace.
`POST /cases/{id}/close|archive`: expected_version.
`PUT|DELETE /cases/{id}/follow`.

## Discussion and hints

`GET|POST /cases/{id}/comments`, POST `{body}`. Response `{id,case_id,author,author_display_name,body,created_at,helpful,is_mine,version,moderation_status}`.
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
`PUT /claims/{id}/consent`: `{expected_version,status:granted|declined|revoked}`.
`POST /cases/{id}/resolution`: `{expected_version:<case version>,outcome:found_contact|found_no_contact|information_received|item_returned|pet_returned,verification_kind:participant_confirmed|author_reported,claim_id:null|UUID,decisive_hint_id:null|UUID}`.
`GET /cases/{id}/resolution`; `POST /resolutions/{id}/confirm|reject|cancel`: `{expected_version:<resolution version>}`.
Resolution `{id,case_id,status,version,outcome,verification_kind,claim_id,decisive_hint_id,owner_confirmed,participant_confirmed,confirmed_at}`. Creating personal/witness/external resolution confirms owner and finalizes when requirements fulfilled; item/pet waits participant.

## Chats / activity

`GET /chats`, `GET /chats/{id}` -> `{id,case_id,case_number,title,status,counterparty:null|{id,username,rank},last_message:null|Message,unread_count,last_read_seq,version}`.
Message `{id,chat_id,sender_id:UUID|null,client_message_id,seq,body,created_at,is_mine}`. Deleted author messages immediately use a neutral tombstone with null sender_id.
`GET /chats/{id}/messages?after_seq=&before_seq=&limit=` uses one direction only; `next_cursor` is an unsigned numeric seq to pass as `before_seq` for older history or `after_seq` for new messages (not the signed list cursor). Maximum page size 50. `POST` `{body,client_message_id,own_contact_confirmed:false}`.
`PUT /chats/{id}/read` `{last_read_seq}`. `POST /chats/{id}/revoke-consent` `{expected_version}`.
`GET /notifications`; `{id,type,title,case_id,entity_id,created_at,read_at}`. `GET /notifications/unread-count` -> `{count}`. `PUT /notifications/{id}/read`, `PUT /notifications/read-all`.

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
