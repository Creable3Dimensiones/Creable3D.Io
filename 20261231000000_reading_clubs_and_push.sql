begin;

create table if not exists public.reader_user_codes (
    user_id uuid primary key references auth.users(id) on delete cascade,
    code text not null unique check (code ~ '^[A-HJ-NP-Z]{3}[0-9]{3}$'),
    created_at timestamptz not null default now()
);

alter table public.reader_user_codes enable row level security;

create or replace function public.generate_reader_user_code()
returns text
language plpgsql
volatile
set search_path = public, pg_temp
as $$
declare
    letters constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ';
    candidate text;
begin
    loop
        candidate := '';
        for i in 1..3 loop
            candidate := candidate || substr(letters, floor(random() * length(letters) + 1)::integer, 1);
        end loop;
        for i in 1..3 loop
            candidate := candidate || floor(random() * 10)::integer::text;
        end loop;
        exit when not exists (select 1 from public.reader_user_codes where code = candidate);
    end loop;
    return candidate;
end;
$$;

revoke all on function public.generate_reader_user_code() from public, anon, authenticated;

create or replace function public.assign_reader_user_code()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    loop
        begin
            insert into public.reader_user_codes (user_id, code)
            values (new.id, public.generate_reader_user_code());
            return new;
        exception when unique_violation then
            if exists (select 1 from public.reader_user_codes where user_id = new.id) then
                return new;
            end if;
        end;
    end loop;
end;
$$;

revoke all on function public.assign_reader_user_code() from public, anon, authenticated;

drop trigger if exists assign_reader_user_code_after_signup on auth.users;
create trigger assign_reader_user_code_after_signup
    after insert on auth.users
    for each row execute function public.assign_reader_user_code();

do $$
declare
    reader record;
begin
    for reader in
        select users.id
        from auth.users as users
        where not exists (
            select 1 from public.reader_user_codes as codes where codes.user_id = users.id
        )
    loop
        loop
            begin
                insert into public.reader_user_codes (user_id, code)
                values (reader.id, public.generate_reader_user_code());
                exit;
            exception when unique_violation then
                exit when exists (
                    select 1 from public.reader_user_codes where user_id = reader.id
                );
            end;
        end loop;
    end loop;
end;
$$;

create or replace function public.get_my_reader_user_code()
returns text
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select code
    from public.reader_user_codes
    where user_id = auth.uid();
$$;

revoke all on function public.get_my_reader_user_code() from public, anon;
grant execute on function public.get_my_reader_user_code() to authenticated;

create table if not exists public.reading_clubs (
    id uuid primary key default gen_random_uuid(),
    name text not null check (length(btrim(name)) between 2 and 60),
    book_title text not null check (length(btrim(book_title)) between 1 and 160),
    book_author text not null default '',
    created_by uuid not null references auth.users(id) on delete cascade,
    created_at timestamptz not null default now()
);

create table if not exists public.reading_club_members (
    club_id uuid not null references public.reading_clubs(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    role text not null default 'member' check (role in ('owner', 'member')),
    joined_at timestamptz not null default now(),
    primary key (club_id, user_id)
);

create index if not exists reading_club_members_user_id_idx
    on public.reading_club_members (user_id, joined_at desc);

create table if not exists public.reading_club_invitations (
    id uuid primary key default gen_random_uuid(),
    club_id uuid not null references public.reading_clubs(id) on delete cascade,
    inviter_id uuid not null references auth.users(id) on delete cascade,
    invitee_id uuid not null references auth.users(id) on delete cascade,
    status text not null default 'pending' check (status in ('pending', 'accepted', 'declined')),
    created_at timestamptz not null default now(),
    responded_at timestamptz,
    check (inviter_id <> invitee_id)
);

create unique index if not exists reading_club_pending_invitation_idx
    on public.reading_club_invitations (club_id, invitee_id)
    where status = 'pending';

create index if not exists reading_club_invitations_invitee_idx
    on public.reading_club_invitations (invitee_id, created_at desc)
    where status = 'pending';

create index if not exists reading_club_invitations_inviter_created_idx
    on public.reading_club_invitations (inviter_id, created_at desc);

create table if not exists public.reading_club_comments (
    id uuid primary key default gen_random_uuid(),
    club_id uuid not null references public.reading_clubs(id) on delete cascade,
    user_id uuid not null references auth.users(id) on delete cascade,
    author_name text not null default 'Lector',
    comment text not null check (length(btrim(comment)) between 1 and 600),
    created_at timestamptz not null default now()
);

create index if not exists reading_club_comments_club_created_idx
    on public.reading_club_comments (club_id, created_at desc);

create or replace function public.is_reading_club_member(p_club_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select exists (
        select 1
        from public.reading_club_members as member
        where member.club_id = p_club_id
          and member.user_id = auth.uid()
    );
$$;

revoke all on function public.is_reading_club_member(uuid) from public, anon;
grant execute on function public.is_reading_club_member(uuid) to authenticated;

alter table public.reading_clubs enable row level security;
alter table public.reading_club_members enable row level security;
alter table public.reading_club_invitations enable row level security;
alter table public.reading_club_comments enable row level security;

drop policy if exists "Club members can view their clubs" on public.reading_clubs;
create policy "Club members can view their clubs"
    on public.reading_clubs for select to authenticated
    using (public.is_reading_club_member(id));

drop policy if exists "Club members can view fellow members" on public.reading_club_members;
create policy "Club members can view fellow members"
    on public.reading_club_members for select to authenticated
    using (public.is_reading_club_member(club_id));

drop policy if exists "Users can view their club invitations" on public.reading_club_invitations;
create policy "Users can view their club invitations"
    on public.reading_club_invitations for select to authenticated
    using (auth.uid() = inviter_id or auth.uid() = invitee_id);

drop policy if exists "Club members can read club comments" on public.reading_club_comments;
create policy "Club members can read club comments"
    on public.reading_club_comments for select to authenticated
    using (public.is_reading_club_member(club_id));

drop policy if exists "Club members can post their own comments" on public.reading_club_comments;
create policy "Club members can post their own comments"
    on public.reading_club_comments for insert to authenticated
    with check (auth.uid() = user_id and public.is_reading_club_member(club_id));

grant select on public.reading_clubs, public.reading_club_members, public.reading_club_invitations,
    public.reading_club_comments to authenticated;
grant insert on public.reading_club_comments to authenticated;

create or replace function public.create_reading_club(
    p_name text,
    p_book_title text,
    p_book_author text default ''
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    club_id uuid;
begin
    if auth.uid() is null then
        raise exception 'Authentication required';
    end if;
    if length(btrim(coalesce(p_name, ''))) not between 2 and 60 then
        raise exception 'Club name must be between 2 and 60 characters';
    end if;
    if length(btrim(coalesce(p_book_title, ''))) not between 1 and 160 then
        raise exception 'Book title is required';
    end if;

    insert into public.reading_clubs (name, book_title, book_author, created_by)
    values (btrim(p_name), btrim(p_book_title), btrim(coalesce(p_book_author, '')), auth.uid())
    returning id into club_id;

    insert into public.reading_club_members (club_id, user_id, role)
    values (club_id, auth.uid(), 'owner');
    return club_id;
end;
$$;

create or replace function public.invite_to_reading_club(p_club_id uuid, p_user_code text)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    invitee uuid;
    invitation_id uuid;
begin
    if auth.uid() is null or not public.is_reading_club_member(p_club_id) then
        raise exception 'Only club members can invite readers';
    end if;
    if (
        select count(*)
        from public.reading_club_invitations
        where inviter_id = auth.uid()
          and created_at > now() - interval '1 hour'
    ) >= 20 then
        raise exception 'Invitation rate limit reached';
    end if;

    select user_id into invitee
    from public.reader_user_codes
    where code = upper(btrim(coalesce(p_user_code, '')));

    if invitee is null then
        raise exception 'Reader code not found';
    end if;
    if invitee = auth.uid() then
        raise exception 'You cannot invite yourself';
    end if;
    if exists (
        select 1 from public.reading_club_members
        where club_id = p_club_id and user_id = invitee
    ) then
        raise exception 'Reader is already a club member';
    end if;

    select id into invitation_id
    from public.reading_club_invitations
    where club_id = p_club_id and invitee_id = invitee and status = 'pending';
    if invitation_id is not null then
        return invitation_id;
    end if;

    insert into public.reading_club_invitations (club_id, inviter_id, invitee_id)
    values (p_club_id, auth.uid(), invitee)
    returning id into invitation_id;
    return invitation_id;
end;
$$;

create or replace function public.respond_to_reading_club_invitation(
    p_invitation_id uuid,
    p_accept boolean
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    invitation public.reading_club_invitations%rowtype;
begin
    if auth.uid() is null then
        raise exception 'Authentication required';
    end if;

    select * into invitation
    from public.reading_club_invitations
    where id = p_invitation_id
      and invitee_id = auth.uid()
      and status = 'pending'
    for update;

    if not found then
        raise exception 'Pending invitation not found';
    end if;

    update public.reading_club_invitations
    set status = case when p_accept then 'accepted' else 'declined' end,
        responded_at = now()
    where id = p_invitation_id;

    if p_accept then
        insert into public.reading_club_members (club_id, user_id)
        values (invitation.club_id, auth.uid())
        on conflict (club_id, user_id) do nothing;
    end if;
    return p_accept;
end;
$$;

create or replace function public.get_reading_club_progress(p_club_id uuid)
returns table (
    user_id uuid,
    reader_name text,
    current_page bigint,
    total_pages bigint,
    reading_seconds bigint
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select
        member.user_id,
        coalesce(stats.reader_name, 'Lector'),
        case when coalesce(book.item ->> 'current_page', '') ~ '^[0-9]+$'
            then (book.item ->> 'current_page')::bigint else 0 end,
        case when coalesce(book.item ->> 'total_pages', '') ~ '^[0-9]+$'
            then (book.item ->> 'total_pages')::bigint else 0 end,
        case when coalesce(book.item ->> 'reading_seconds', '') ~ '^[0-9]+([.][0-9]+)?$'
            then floor(greatest(0, (book.item ->> 'reading_seconds')::numeric))::bigint else 0 end
    from public.reading_club_members as member
    join public.reading_clubs as club on club.id = member.club_id
    left join public.reader_stats as stats on stats.user_id = member.user_id
    left join public.reader_profiles as profile on profile.user_id = member.user_id
    left join lateral (
        select active.item
        from jsonb_array_elements(
            case when jsonb_typeof(profile.currently_reading) = 'array'
                then profile.currently_reading else '[]'::jsonb end
        ) with ordinality as active(item, ordinal)
        where lower(btrim(active.item ->> 'title')) = lower(btrim(club.book_title))
        order by active.ordinal
        limit 1
    ) as book on true
    where member.club_id = p_club_id
      and public.is_reading_club_member(p_club_id)
    order by member.joined_at;
$$;

revoke all on function public.create_reading_club(text, text, text) from public, anon;
revoke all on function public.invite_to_reading_club(uuid, text) from public, anon;
revoke all on function public.respond_to_reading_club_invitation(uuid, boolean) from public, anon;
revoke all on function public.get_reading_club_progress(uuid) from public, anon;
grant execute on function public.create_reading_club(text, text, text) to authenticated;
grant execute on function public.invite_to_reading_club(uuid, text) to authenticated;
grant execute on function public.respond_to_reading_club_invitation(uuid, boolean) to authenticated;
grant execute on function public.get_reading_club_progress(uuid) to authenticated;

create table if not exists public.push_subscriptions (
    endpoint text primary key check (
        endpoint ~ '^https://([[:alnum:]-]+\.)*(fcm\.googleapis\.com|push\.services\.mozilla\.com|push\.apple\.com)/'
    ),
    user_id uuid not null references auth.users(id) on delete cascade,
    subscription jsonb not null check (
        jsonb_typeof(subscription) = 'object'
        and subscription ->> 'endpoint' = endpoint
    ),
    comments_enabled boolean not null default true,
    created_at timestamptz not null default now()
);

create index if not exists push_subscriptions_user_id_idx
    on public.push_subscriptions (user_id);

alter table public.push_subscriptions enable row level security;

drop policy if exists "Readers manage their own push subscriptions" on public.push_subscriptions;
create policy "Readers manage their own push subscriptions"
    on public.push_subscriptions for all to authenticated
    using (auth.uid() = user_id)
    with check (auth.uid() = user_id);

grant select, insert, update, delete on public.push_subscriptions to authenticated;

create table if not exists public.reading_reminders (
    user_id uuid primary key references auth.users(id) on delete cascade,
    enabled boolean not null default false,
    reminder_time time not null default '20:00',
    timezone text not null default 'UTC',
    last_sent_on date,
    updated_at timestamptz not null default now()
);

create or replace function public.validate_reading_reminder_timezone()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
    if not exists (select 1 from pg_timezone_names where name = new.timezone) then
        raise exception 'Invalid time zone';
    end if;
    return new;
end;
$$;

revoke all on function public.validate_reading_reminder_timezone() from public, anon, authenticated;

drop trigger if exists validate_reading_reminder_timezone_before_write on public.reading_reminders;
create trigger validate_reading_reminder_timezone_before_write
    before insert or update of timezone on public.reading_reminders
    for each row execute function public.validate_reading_reminder_timezone();

alter table public.reading_reminders enable row level security;

drop policy if exists "Readers manage their own reminders" on public.reading_reminders;
create policy "Readers manage their own reminders"
    on public.reading_reminders for all to authenticated
    using (auth.uid() = user_id)
    with check (auth.uid() = user_id);

grant select, insert, update, delete on public.reading_reminders to authenticated;

create or replace function public.save_reading_reminder(
    p_enabled boolean,
    p_reminder_time time,
    p_timezone text
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if auth.uid() is null then
        raise exception 'Authentication required';
    end if;

    insert into public.reading_reminders (user_id, enabled, reminder_time, timezone, updated_at)
    values (auth.uid(), p_enabled, p_reminder_time, p_timezone, now())
    on conflict (user_id) do update
    set enabled = excluded.enabled,
        reminder_time = excluded.reminder_time,
        timezone = excluded.timezone,
        updated_at = excluded.updated_at;
end;
$$;

revoke all on function public.save_reading_reminder(boolean, time, text) from public, anon;
grant execute on function public.save_reading_reminder(boolean, time, text) to authenticated;

create table if not exists public.push_notification_queue (
    id bigint generated always as identity primary key,
    user_id uuid not null references auth.users(id) on delete cascade,
    kind text not null check (kind in ('comment', 'reading_reminder')),
    dedupe_key text not null,
    title text not null,
    body text not null,
    path text not null default '/',
    created_at timestamptz not null default now(),
    sent_at timestamptz,
    claimed_until timestamptz,
    attempts integer not null default 0,
    last_error text,
    unique (kind, dedupe_key)
);

create index if not exists push_notification_queue_pending_idx
    on public.push_notification_queue (created_at)
    where sent_at is null;

alter table public.push_notification_queue enable row level security;

create or replace function public.queue_review_comment_push()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    recipient_id uuid;
    review_title text;
begin
    select review.user_id, review.book_title
      into recipient_id, review_title
    from public.public_reviews as review
    where review.id = new.review_id;

    if recipient_id is not null and recipient_id <> new.user_id then
        insert into public.push_notification_queue (user_id, kind, dedupe_key, title, body, path)
        values (
            recipient_id,
            'comment',
            'review:' || new.id::text,
            'Nuevo comentario en tu reseña',
            left(coalesce(new.author_name, 'Alguien') || ' comentó sobre “' || coalesce(review_title, 'tu libro') || '”.', 180),
            '/?tab=social'
        )
        on conflict (kind, dedupe_key) do nothing;
    end if;
    return new;
end;
$$;

create or replace function public.queue_social_post_comment_push()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    recipient_id uuid;
    post_title text;
begin
    select post.user_id, post.title
      into recipient_id, post_title
    from public.social_posts as post
    where post.id = new.post_id;

    if recipient_id is not null and recipient_id <> new.user_id then
        insert into public.push_notification_queue (user_id, kind, dedupe_key, title, body, path)
        values (
            recipient_id,
            'comment',
            'social:' || new.id::text,
            'Nuevo comentario en tu publicación',
            left(coalesce(new.author_name, 'Alguien') || ' comentó en “' || coalesce(post_title, 'tu publicación') || '”.', 180),
            '/?tab=social'
        )
        on conflict (kind, dedupe_key) do nothing;
    end if;
    return new;
end;
$$;

revoke all on function public.queue_review_comment_push() from public, anon, authenticated;
revoke all on function public.queue_social_post_comment_push() from public, anon, authenticated;

do $$
begin
    if to_regclass('public.review_comments') is not null then
        execute 'drop trigger if exists queue_review_comment_push_after_insert on public.review_comments';
        execute 'create trigger queue_review_comment_push_after_insert after insert on public.review_comments for each row execute function public.queue_review_comment_push()';
    end if;
    if to_regclass('public.social_post_comments') is not null then
        execute 'drop trigger if exists queue_social_post_comment_push_after_insert on public.social_post_comments';
        execute 'create trigger queue_social_post_comment_push_after_insert after insert on public.social_post_comments for each row execute function public.queue_social_post_comment_push()';
    end if;
end;
$$;

create or replace function public.enqueue_due_reading_reminders(p_now timestamptz default now())
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    enqueued_count integer;
begin
    with due as (
        update public.reading_reminders as reminder
        set last_sent_on = (p_now at time zone reminder.timezone)::date,
            updated_at = p_now
        where reminder.enabled
          and (reminder.last_sent_on is null
               or reminder.last_sent_on < (p_now at time zone reminder.timezone)::date)
          and (p_now at time zone reminder.timezone)::time >= reminder.reminder_time
        returning reminder.user_id, reminder.last_sent_on
    )
    insert into public.push_notification_queue (user_id, kind, dedupe_key, title, body, path)
    select
        due.user_id,
        'reading_reminder',
        due.user_id::text || ':' || due.last_sent_on::text,
        'Hora de leer 📚',
        'Tu lectura te espera. Abrí CREABLE y retomá tu libro.',
        '/'
    from due
    on conflict (kind, dedupe_key) do nothing;

    get diagnostics enqueued_count = row_count;
    return enqueued_count;
end;
$$;

create or replace function public.claim_push_notifications(p_limit integer default 50)
returns setof public.push_notification_queue
language sql
security definer
set search_path = public, pg_temp
as $$
    with claimable as (
        select queue.id
        from public.push_notification_queue as queue
        where queue.sent_at is null
          and queue.attempts < 8
          and (queue.claimed_until is null or queue.claimed_until < now())
        order by queue.created_at
        for update skip locked
        limit greatest(1, least(coalesce(p_limit, 50), 100))
    )
    update public.push_notification_queue as queue
    set claimed_until = now() + interval '2 minutes',
        attempts = queue.attempts + 1
    from claimable
    where queue.id = claimable.id
    returning queue.*;
$$;

revoke all on function public.enqueue_due_reading_reminders(timestamptz) from public, anon, authenticated;
revoke all on function public.claim_push_notifications(integer) from public, anon, authenticated;
grant execute on function public.enqueue_due_reading_reminders(timestamptz) to service_role;
grant execute on function public.claim_push_notifications(integer) to service_role;

commit;
