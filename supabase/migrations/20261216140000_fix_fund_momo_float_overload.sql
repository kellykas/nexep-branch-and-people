-- The 8-argument fund_momo_float() already defaults _float_type to
-- 'mobile_money', so the old 7-argument overload is redundant. Keeping both
-- makes PostgREST reject calls with PGRST203 or a stale schema-cache error.
DROP FUNCTION IF EXISTS public.fund_momo_float(text, text, numeric, text, uuid, text, text);

REVOKE ALL ON FUNCTION public.fund_momo_float(text, text, numeric, text, uuid, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fund_momo_float(text, text, numeric, text, uuid, text, text, text) TO authenticated;

NOTIFY pgrst, 'reload schema';
