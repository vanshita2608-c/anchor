-- 011: Live group activity.
--
-- One row per change in a shared group (item added, edited, removed, moved
-- in, member joined, access granted...). Members subscribe to it through
-- Supabase Realtime, which applies these RLS policies per subscriber, so a
-- phone only hears about groups it belongs to.
--
-- Zero-knowledge: `detail` (the item's title) is AES-256-GCM encrypted with
-- the group key on the device. The server sees "a document was added", never
-- which one. actor_name and created_at are set here, not by the client, so
-- nobody can post an event in someone else's name.

CREATE TABLE IF NOT EXISTS public.group_activity (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    family_id UUID NOT NULL REFERENCES public.families(id) ON DELETE CASCADE,
    actor_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    actor_name TEXT,
    action TEXT NOT NULL CHECK (action IN (
        'ITEM_ADDED', 'ITEM_EDITED', 'ITEM_DELETED', 'ITEM_MOVED_IN', 'ITEM_MOVED_OUT',
        'MEMBER_JOINED', 'MEMBER_LEFT', 'MEMBER_REMOVED', 'ACCESS_GRANTED', 'KEY_ROTATED')),
    item_type TEXT CHECK (item_type IN ('DOCUMENT', 'PASSWORD', 'MEMBER')),
    item_id UUID,
    detail TEXT,                -- 'enc1:...' under the group key, or NULL
    key_version INT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_group_activity_family_time ON public.group_activity(family_id, created_at DESC);

CREATE OR REPLACE FUNCTION public.stamp_group_activity()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
    NEW.actor_id := auth.uid();
    NEW.created_at := NOW();
    NEW.actor_name := coalesce(
        (SELECT nullif(display_name, '') FROM family_members WHERE family_id = NEW.family_id AND user_id = auth.uid()),
        (SELECT nullif(full_name, '') FROM profiles WHERE id = auth.uid()),
        'A member');
    RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_stamp_group_activity ON public.group_activity;
CREATE TRIGGER trg_stamp_group_activity BEFORE INSERT ON public.group_activity
    FOR EACH ROW EXECUTE FUNCTION public.stamp_group_activity();

ALTER TABLE public.group_activity ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Members read group activity" ON public.group_activity;
DROP POLICY IF EXISTS "Members post group activity" ON public.group_activity;
CREATE POLICY "Members read group activity" ON public.group_activity FOR SELECT
    USING (public.is_family_member(family_id));
CREATE POLICY "Members post group activity" ON public.group_activity FOR INSERT
    WITH CHECK (actor_id = auth.uid() AND public.is_family_member(family_id));
-- No UPDATE or DELETE policies: the activity history is append-only.
GRANT SELECT, INSERT ON public.group_activity TO authenticated;

-- Stream inserts to subscribed members.
DO $$ BEGIN
    IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
       AND NOT EXISTS (SELECT 1 FROM pg_publication_tables
                       WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'group_activity') THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.group_activity;
    END IF;
END $$;

NOTIFY pgrst, 'reload schema';
