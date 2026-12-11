-- 012: SOS alerts over the group activity stream.
--
-- SOS_ALERT    a member needs help: location + medical summary
-- SOS_UPDATE   a newer location while their SOS screen is open
-- SOS_RESOLVED they marked themselves safe
--
-- They ride on group_activity (011), so they get the same RLS (members only),
-- server-stamped author and time, append-only history and Realtime delivery.
-- The location and medical details are in `detail`, encrypted on the phone
-- with the group key: the server can't see where anyone is.

ALTER TABLE public.group_activity DROP CONSTRAINT IF EXISTS group_activity_action_check;
ALTER TABLE public.group_activity ADD CONSTRAINT group_activity_action_check CHECK (action IN (
    'ITEM_ADDED', 'ITEM_EDITED', 'ITEM_DELETED', 'ITEM_MOVED_IN', 'ITEM_MOVED_OUT',
    'MEMBER_JOINED', 'MEMBER_LEFT', 'MEMBER_REMOVED', 'ACCESS_GRANTED', 'KEY_ROTATED',
    'SOS_ALERT', 'SOS_UPDATE', 'SOS_RESOLVED'));

ALTER TABLE public.group_activity DROP CONSTRAINT IF EXISTS group_activity_item_type_check;
ALTER TABLE public.group_activity ADD CONSTRAINT group_activity_item_type_check
    CHECK (item_type IN ('DOCUMENT', 'PASSWORD', 'MEMBER', 'SOS'));

CREATE INDEX IF NOT EXISTS idx_group_activity_sos ON public.group_activity(created_at DESC)
    WHERE action IN ('SOS_ALERT', 'SOS_UPDATE', 'SOS_RESOLVED');
