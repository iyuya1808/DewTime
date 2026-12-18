-- Server-only erasure for accounts that requested deletion in 1.1.0 (called by the Firebase function
-- processAccountDeletions with the secret key). service_role has no table privileges, so this runs as owner.
-- Returns the rows left for the user; all zeros means the account is gone. Safe to call repeatedly.
create or replace function public.erase_legacy_user(target uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  delete from auth.users where id = target;
  -- Cascaded deletes write audit rows, so remove the audit trail last.
  delete from public.legacy_write_events where user_id = target;
  return jsonb_build_object(
    'auth_users',(select count(*) from auth.users where id = target),
    'active_fishes',(select count(*) from public.active_fishes where user_id = target),
    'collected_fishes',(select count(*) from public.collected_fishes where user_id = target),
    'fish_care_records',(select count(*) from public.fish_care_records where user_id = target),
    'aquariums',(select count(*) from public.aquariums where user_id = target),
    'user_profiles',(select count(*) from public.user_profiles where user_id = target),
    'user_purchases',(select count(*) from public.user_purchases where user_id = target),
    'app_review_requests',(select count(*) from public.app_review_requests where user_id = target),
    'legacy_write_events',(select count(*) from public.legacy_write_events where user_id = target));
end;
$$;
revoke execute on function public.erase_legacy_user(uuid) from public, anon, authenticated;
grant execute on function public.erase_legacy_user(uuid) to service_role;
