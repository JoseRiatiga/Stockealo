-- 0.18.14: funciones de uso interno; solo las llaman otras funciones de la nube.

revoke execute on function public._plan_period_start(text, text, text) from public, anon, authenticated;
revoke execute on function public.branch_allowance(text) from public, anon, authenticated;
revoke execute on function public.branch_usable(text) from public, anon, authenticated;
revoke execute on function public._check_branch_write(text, text) from public, anon, authenticated;
revoke execute on function public._check_sale() from public, anon, authenticated;
revoke execute on function public._check_cash_movement() from public, anon, authenticated;
revoke execute on function public._check_branch() from public, anon, authenticated;
revoke execute on function public._check_branch_row() from public, anon, authenticated;
revoke execute on function public._check_cash_movement_branch() from public, anon, authenticated;
