-- MOREX SHOPPING: harden public order RPC input validation.
-- Apply this migration to the Supabase project only after review/approval.

CREATE OR REPLACE FUNCTION public.place_store_order(
  p_customer_name text,
  p_customer_phone text,
  p_delivery_address text,
  p_items jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_order_id text := 'MX-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
  v_items jsonb := '[]'::jsonb;
  v_total numeric := 0;
  v_item jsonb;
  v_product_id text;
  v_qty integer;
  v_product public.products%rowtype;
BEGIN
  IF length(trim(coalesce(p_customer_name, ''))) NOT BETWEEN 1 AND 120
     OR length(regexp_replace(coalesce(p_customer_phone, ''), '[^0-9]', '', 'g')) NOT BETWEEN 8 AND 15
     OR length(trim(coalesce(p_delivery_address, ''))) NOT BETWEEN 5 AND 1000
     OR p_items IS NULL
     OR jsonb_typeof(p_items) IS DISTINCT FROM 'array'
     OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION 'Please provide valid delivery details and cart items';
  END IF;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    IF jsonb_typeof(v_item) IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'Invalid cart item';
    END IF;

    v_product_id := nullif(trim(v_item->>'id'), '');
    IF v_product_id IS NULL
       OR coalesce(v_item->>'qty', '') !~ '^[0-9]{1,3}$' THEN
      RAISE EXCEPTION 'Invalid cart item';
    END IF;

    v_qty := (v_item->>'qty')::integer;
    IF v_qty < 1 OR v_qty > 999 THEN
      RAISE EXCEPTION 'Invalid item quantity';
    END IF;

    SELECT * INTO v_product
    FROM public.products
    WHERE id = v_product_id AND is_active = true
    FOR UPDATE;

    IF NOT FOUND OR v_product.stock < v_qty THEN
      RAISE EXCEPTION 'An item is unavailable or has insufficient stock';
    END IF;

    UPDATE public.products
    SET stock = stock - v_qty, updated_at = now()
    WHERE id = v_product_id;

    v_total := v_total + v_product.price * v_qty;
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'id', v_product.id,
      'name', v_product.name,
      'price', v_product.price,
      'qty', v_qty
    ));
  END LOOP;

  INSERT INTO public.orders(
    id, customer_name, customer_phone, delivery_address, items, total, status
  )
  VALUES (
    v_order_id,
    trim(p_customer_name),
    trim(p_customer_phone),
    trim(p_delivery_address),
    v_items,
    v_total,
    'New'
  );

  RETURN jsonb_build_object(
    'id', v_order_id,
    'total', v_total,
    'items', v_items,
    'status', 'New'
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.track_order(
  p_order_id text,
  p_phone text
)
RETURNS TABLE(
  order_id text,
  status text,
  total numeric,
  items jsonb,
  created_at timestamptz
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $function$
  SELECT o.id, o.status, o.total, o.items, o.created_at
  FROM public.orders AS o
  WHERE lower(o.id) = lower(trim(coalesce(p_order_id, '')))
    AND length(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g')) BETWEEN 8 AND 15
    AND regexp_replace(o.customer_phone, '[^0-9]', '', 'g')
        = regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g')
  LIMIT 1;
$function$;
