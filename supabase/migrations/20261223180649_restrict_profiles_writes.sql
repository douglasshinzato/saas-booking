-- A política profiles_update permitia que um usuário trocasse o próprio
-- establishment_id e acessasse os dados de outro estabelecimento.
-- O cadastro cria o perfil pelo trigger handle_new_user (security definer).
revoke insert, update on public.profiles from anon, authenticated;
grant update (full_name) on public.profiles to authenticated;
