-- Harden the cross-company read path.
--
-- get_public_receipt, get_staff_id_card and the service-request functions are
-- SECURITY DEFINER, so they bypass company_isolation. Each one looked its rows
-- up by id or token alone: a staff member of one company could read another
-- company's receipt, ID card or service request by holding its id.
--
-- Every lookup below is now tied to the company that owns the row:
--   * the ID card follows its own token to the profile, and every branch, role
--     and settings row is read inside that profile's company;
--   * a public receipt resolves its branch, network, customer and teller inside
--     the receipt's own company, and the printed header comes from that same
--     company rather than whichever settings row was found first;
--   * the staff request functions only touch requests of the caller's company.
--
-- Anonymous receipt and ID-card pages keep working: they are scoped by the row
-- the token/id points at, not by a signed-in session.

-- 1. Staff ID card ---------------------------------------------------------
-- company_settings lost its id column in the multi-company foundation, so the
-- four settings subqueries are re-keyed on company_id, and the branch and role
-- lookups are pinned to the card holder's company.

CREATE OR REPLACE FUNCTION public.get_staff_id_card(_token uuid)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_build_object(
    'displayName', p.display_name,
    'staffCode', coalesce(p.staff_code, ''),
    'active', p.active,
    'photoPath', coalesce(p.photo_path, ''),
    'email', coalesce(p.email, ''),
    'phone', coalesce(p.phone, ''),
    'branchName', coalesce((
      SELECT b.name FROM public.branch_assignments a
      JOIN public.branches b ON b.id = a.branch_id AND b.company_id = p.company_id
      WHERE a.user_id = p.id AND a.company_id = p.company_id
      ORDER BY b.code LIMIT 1), ''),
    'branchAddress', coalesce((
      SELECT b.address FROM public.branch_assignments a
      JOIN public.branches b ON b.id = a.branch_id AND b.company_id = p.company_id
      WHERE a.user_id = p.id AND a.company_id = p.company_id
      ORDER BY b.code LIMIT 1), ''),
    'roles', coalesce((
      SELECT jsonb_agg(r.role ORDER BY r.role) FROM public.user_roles r
      WHERE r.user_id = p.id AND r.company_id = p.company_id), '[]'::jsonb),
    'companyName', coalesce((SELECT s.company_name FROM public.company_settings s WHERE s.company_id = p.company_id), ''),
    'companyAddress', coalesce((SELECT s.address FROM public.company_settings s WHERE s.company_id = p.company_id), ''),
    'companyPhone', coalesce((SELECT s.phone FROM public.company_settings s WHERE s.company_id = p.company_id), ''),
    'companyEmail', coalesce((SELECT s.email FROM public.company_settings s WHERE s.company_id = p.company_id), '')
  )
  FROM public.profiles p
  WHERE p.id_card_token = _token
$$;

REVOKE ALL ON FUNCTION public.get_staff_id_card(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_staff_id_card(uuid) TO anon, authenticated;

-- 2. Public receipt -------------------------------------------------------
-- A receipt link is meant to be shareable, so the row itself is readable by
-- whoever holds its id. What must not cross companies is everything joined to
-- it: the branch, the teller, the network, the customer and the header.

CREATE OR REPLACE FUNCTION public.get_public_receipt(_kind text, _id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT CASE
    WHEN _kind = 'fx' THEN (
      SELECT jsonb_build_object(
        'kind', 'fx',
        'id', f.id,
        'type', f.type,
        'currency', f.currency,
        'foreignAmount', f.foreign_amount,
        'rate', f.rate,
        'ugxAmount', f.ugx_amount,
        'costAmount', f.cost_amount,
        'margin', f.margin,
        'settlement', f.settlement,
        'receiptNo', f.receipt_no,
        'customerRef', f.customer_ref,
        'notes', f.notes,
        'entryDate', f.entry_date,
        'branchName', b.name,
        'servedBy', COALESCE(p.display_name, '')
      )
      FROM public.fx_transactions f
      JOIN public.branches b ON b.id = f.branch_id AND b.company_id = f.company_id
      LEFT JOIN public.profiles p ON p.id = f.created_by AND p.company_id = f.company_id
      WHERE f.id = _id
    )
    WHEN _kind = 'momo' THEN (
      SELECT jsonb_build_object(
        'kind', 'momo',
        'id', m.id,
        'network', m.network,
        'networkName', COALESCE(n.name, m.network),
        'type', m.type,
        'amount', m.amount,
        'commission', m.commission,
        'currency', m.currency,
        'foreignAmount', m.foreign_amount,
        'rate', m.rate,
        'customer', COALESCE(c.name, NULLIF(m.customer_ref, ''), 'Walk-in'),
        'networkRef', m.network_ref,
        'notes', m.notes,
        'entryDate', m.entry_date,
        'branchName', b.name,
        'servedBy', COALESCE(p.display_name, '')
      )
      FROM public.momo_transactions m
      JOIN public.branches b ON b.id = m.branch_id AND b.company_id = m.company_id
      LEFT JOIN public.momo_networks n ON n.company_id = m.company_id AND n.code = m.network
      LEFT JOIN public.customers c ON c.id = m.customer_id AND c.company_id = m.company_id
      LEFT JOIN public.profiles p ON p.id = m.created_by AND p.company_id = m.company_id
      WHERE m.id = _id
    )
    ELSE NULL
  END;
$$;

REVOKE ALL ON FUNCTION public.get_public_receipt(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_receipt(text, uuid) TO anon, authenticated;

-- The header printed on a receipt belongs to the receipt's company. The old
-- zero-argument version returned a single settings row for the whole platform,
-- which with more than one company printed the wrong company's details.
DROP FUNCTION IF EXISTS public.get_public_receipt_company();

CREATE OR REPLACE FUNCTION public.get_public_receipt_company(_kind text, _id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'companyName', s.company_name,
    'address', s.address,
    'phone', s.phone,
    'email', s.email,
    'taxNumber', s.tax_number,
    'receiptFormat', s.receipt_format,
    'receiptFooter', s.receipt_footer
  )
  FROM public.company_settings s
  WHERE s.company_id = CASE
    WHEN _kind = 'fx' THEN (SELECT f.company_id FROM public.fx_transactions f WHERE f.id = _id)
    WHEN _kind = 'momo' THEN (SELECT m.company_id FROM public.momo_transactions m WHERE m.id = _id)
  END
$$;

REVOKE ALL ON FUNCTION public.get_public_receipt_company(text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_receipt_company(text, uuid) TO anon, authenticated;

-- 3. Staff service requests -----------------------------------------------
-- These run for a signed-in employee, so the caller's company is the boundary.
-- Reading by id, replying and changing status are all limited to it.

CREATE OR REPLACE FUNCTION public.staff_service_requests()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _company uuid := private.current_company_id();
BEGIN
  IF auth.uid() IS NULL OR NOT private.can_serve_requests() THEN
    RAISE EXCEPTION 'Only staff can read service requests.';
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(
      jsonb_build_object(
        'id', r.id,
        'ticketNo', r.ticket_no,
        'customerName', r.customer_name,
        'phone', r.phone,
        'email', r.email,
        'service', r.service,
        'status', r.status,
        'createdAt', r.created_at,
        'updatedAt', r.updated_at,
        'lastBody', COALESCE(last.body, ''),
        'lastAuthorKind', COALESCE(last.author_kind, 'customer'),
        'messageCount', COALESCE(cnt.total, 0)
      )
      ORDER BY
        CASE r.status WHEN 'waiting' THEN 0 WHEN 'answered' THEN 1 ELSE 2 END,
        r.updated_at DESC
    )
    FROM public.service_requests r
    LEFT JOIN LATERAL (
      SELECT m.body, m.author_kind
      FROM public.service_request_messages m
      WHERE m.request_id = r.id
      ORDER BY m.created_at DESC
      LIMIT 1
    ) last ON true
    LEFT JOIN LATERAL (
      SELECT count(*)::int AS total
      FROM public.service_request_messages m
      WHERE m.request_id = r.id
    ) cnt ON true
    WHERE r.company_id = _company
  ), '[]'::jsonb);
END;
$$;

REVOKE ALL ON FUNCTION public.staff_service_requests() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.staff_service_requests() TO authenticated;

CREATE OR REPLACE FUNCTION public.staff_service_request(_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT private.can_serve_requests() THEN
    RAISE EXCEPTION 'Only staff can read service requests.';
  END IF;

  RETURN (
    SELECT jsonb_build_object(
      'id', r.id,
      'ticketNo', r.ticket_no,
      'customerName', r.customer_name,
      'phone', r.phone,
      'email', r.email,
      'service', r.service,
      'status', r.status,
      'createdAt', r.created_at,
      'updatedAt', r.updated_at,
      'messages', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', m.id,
            'authorKind', m.author_kind,
            'authorName', m.author_name,
            'body', m.body,
            'createdAt', m.created_at
          )
          ORDER BY m.created_at
        )
        FROM public.service_request_messages m
        WHERE m.request_id = r.id
      ), '[]'::jsonb)
    )
    FROM public.service_requests r
    WHERE r.id = _id
      AND r.company_id = private.current_company_id()
  );
END;
$$;

REVOKE ALL ON FUNCTION public.staff_service_request(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.staff_service_request(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.staff_reply_service_request(_id uuid, _message text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _uid uuid := auth.uid();
  _name text;
  _status text;
  _company uuid;
  _body text := btrim(COALESCE(_message, ''));
BEGIN
  IF _uid IS NULL OR NOT private.can_serve_requests() THEN
    RAISE EXCEPTION 'Only staff can reply to service requests.';
  END IF;
  IF length(_body) < 1 OR length(_body) > 2000 THEN
    RAISE EXCEPTION 'Keep replies under 2000 characters.';
  END IF;

  SELECT r.status, r.company_id INTO _status, _company
  FROM public.service_requests r
  WHERE r.id = _id
    AND r.company_id = private.current_company_id()
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'That request no longer exists.';
  END IF;
  IF _status = 'closed' THEN
    RAISE EXCEPTION 'Reopen the request before replying.';
  END IF;

  SELECT COALESCE(NULLIF(btrim(p.display_name), ''), p.email, 'Staff')
  INTO _name
  FROM public.profiles p
  WHERE p.id = _uid;

  INSERT INTO public.service_request_messages (request_id, company_id, author_kind, author_id, author_name, body)
  VALUES (_id, _company, 'staff', _uid, COALESCE(_name, 'Staff'), _body);

  UPDATE public.service_requests
  SET status = 'answered', updated_at = now()
  WHERE id = _id AND company_id = _company;

  RETURN jsonb_build_object('ok', true);
END;
$$;

REVOKE ALL ON FUNCTION public.staff_reply_service_request(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.staff_reply_service_request(uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.set_service_request_status(_id uuid, _status text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  _clean text := btrim(COALESCE(_status, ''));
BEGIN
  IF auth.uid() IS NULL OR NOT private.can_serve_requests() THEN
    RAISE EXCEPTION 'Only staff can change a service request.';
  END IF;
  IF _clean NOT IN ('waiting', 'answered', 'closed') THEN
    RAISE EXCEPTION 'Unknown request status.';
  END IF;

  UPDATE public.service_requests
  SET status = _clean, updated_at = now()
  WHERE id = _id
    AND company_id = private.current_company_id();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'That request no longer exists.';
  END IF;

  RETURN jsonb_build_object('ok', true);
END;
$$;

REVOKE ALL ON FUNCTION public.set_service_request_status(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_service_request_status(uuid, text) TO authenticated;
