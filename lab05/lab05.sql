-- Лабораторная работа №5. Транзакции, функции и триггеры.
BEGIN;

CREATE OR REPLACE FUNCTION place_order(
    p_user_id bigint, p_address_id bigint, p_product_ids bigint[], p_quantities integer[]
)
RETURNS bigint
LANGUAGE plpgsql
SET search_path FROM CURRENT
AS $$
DECLARE
    item record;
    available integer;
    order_id_created bigint;
BEGIN
    IF COALESCE(array_ndims(p_product_ids), 0) <> 1
        OR COALESCE(array_ndims(p_quantities), 0) <> 1
        OR cardinality(p_product_ids) <> cardinality(p_quantities) THEN
        RAISE EXCEPTION 'Укажите непустые одномерные массивы одинаковой длины'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    IF EXISTS (
        SELECT 1 FROM unnest(p_product_ids, p_quantities) AS i(product_id, quantity)
        WHERE i.product_id IS NULL OR i.quantity IS NULL OR i.quantity <= 0
    ) OR cardinality(p_product_ids) <> (
        SELECT COUNT(DISTINCT id) FROM unnest(p_product_ids) AS ids(id)
    ) THEN
        RAISE EXCEPTION 'Позиции должны содержать разные товары и положительные количества'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    -- FOR SHARE защищает принадлежность адреса до записи заказа.
    PERFORM 1 FROM addresses WHERE id = p_address_id AND user_id = p_user_id FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Адрес % не принадлежит пользователю %', p_address_id, p_user_id
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    -- Единый порядок блокировок для параллельных оформлений заказа.
    FOR item IN
        SELECT * FROM unnest(p_product_ids, p_quantities) AS i(product_id, quantity)
        ORDER BY product_id
    LOOP
        PERFORM 1 FROM products WHERE id = item.product_id AND is_active FOR SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Товар % отсутствует или неактивен', item.product_id
                USING ERRCODE = 'check_violation';
        END IF;

        SELECT quantity INTO available
        FROM stock
        WHERE product_id = item.product_id
        FOR UPDATE;

        IF NOT FOUND OR available < item.quantity THEN
            RAISE EXCEPTION 'Недостаточно товара %: доступно %, требуется %',
                item.product_id, COALESCE(available, 0), item.quantity
                USING ERRCODE = 'check_violation';
        END IF;
    END LOOP;

    INSERT INTO orders (user_id, address_id, status)
    VALUES (p_user_id, p_address_id, 'new')
    RETURNING id INTO order_id_created;

    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    SELECT order_id_created, p.id, i.quantity, p.price
    FROM unnest(p_product_ids, p_quantities) AS i(product_id, quantity)
    JOIN products AS p ON p.id = i.product_id;

    UPDATE stock AS s
    SET quantity = s.quantity - i.quantity, updated_at = statement_timestamp()
    FROM unnest(p_product_ids, p_quantities) AS i(product_id, quantity)
    WHERE s.product_id = i.product_id;

    RETURN order_id_created;
END;
$$;

CREATE OR REPLACE FUNCTION seller_revenue(p_seller_id bigint, p_from date, p_to date)
RETURNS numeric
LANGUAGE plpgsql
STABLE
SET search_path FROM CURRENT
AS $$
DECLARE
    revenue numeric;
BEGIN
    IF p_from IS NULL OR p_to IS NULL OR p_from > p_to THEN
        RAISE EXCEPTION 'Некорректный диапазон дат'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT COALESCE(SUM(oi.quantity * oi.unit_price), 0) INTO revenue
    FROM orders AS o
    JOIN order_items AS oi ON oi.order_id = o.id
    JOIN products AS p ON p.id = oi.product_id
    WHERE p.seller_id = p_seller_id
      AND o.status IN ('paid', 'delivered')
      AND o.created_at >= (p_from::timestamp AT TIME ZONE 'UTC')
      AND o.created_at < ((p_to + 1)::timestamp AT TIME ZONE 'UTC');

    RETURN revenue;
END;
$$;

CREATE TABLE IF NOT EXISTS product_price_audit (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id BIGINT NOT NULL,
    old_price NUMERIC(12,2) NOT NULL,
    new_price NUMERIC(12,2) NOT NULL,
    changed_at TIMESTAMPTZ NOT NULL DEFAULT statement_timestamp(),
    changed_by TEXT NOT NULL DEFAULT current_user,
    CONSTRAINT fk_price_audit_product FOREIGN KEY (product_id)
        REFERENCES products(id) ON UPDATE CASCADE ON DELETE CASCADE
);

CREATE OR REPLACE FUNCTION log_product_price_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path FROM CURRENT
AS $$
BEGIN
    INSERT INTO product_price_audit (product_id, old_price, new_price)
    VALUES (NEW.id, OLD.price, NEW.price);
    RETURN NULL;
END;
$$;

CREATE OR REPLACE TRIGGER trg_products_price_audit
AFTER UPDATE OF price ON products
FOR EACH ROW
WHEN (OLD.price IS DISTINCT FROM NEW.price)
EXECUTE FUNCTION log_product_price_change();

ALTER TABLE products ADD COLUMN IF NOT EXISTS rating numeric(3,2) NOT NULL DEFAULT 0
    CONSTRAINT chk_products_rating CHECK (rating BETWEEN 0 AND 5);

WITH scores AS (
    SELECT product_id, ROUND(AVG(score), 2) AS average FROM reviews GROUP BY product_id
)
UPDATE products AS p
SET rating = COALESCE(s.average, 0)
FROM products AS catalog
LEFT JOIN scores AS s ON s.product_id = catalog.id
WHERE catalog.id = p.id AND p.rating IS DISTINCT FROM COALESCE(s.average, 0);

CREATE OR REPLACE FUNCTION refresh_product_rating()
RETURNS trigger
LANGUAGE plpgsql
SET search_path FROM CURRENT
AS $$
DECLARE
    product_ids bigint[];
BEGIN
    IF TG_OP = 'INSERT' THEN
        product_ids := ARRAY[NEW.product_id];
    ELSIF TG_OP = 'DELETE' THEN
        product_ids := ARRAY[OLD.product_id];
    ELSE
        product_ids := ARRAY[OLD.product_id, NEW.product_id];
    END IF;

    -- Сериализуем пересчёт для каждого товара. Блокировка совместима
    -- с KEY SHARE, который берёт проверка внешнего ключа отзыва.
    PERFORM 1 FROM products WHERE id = ANY(product_ids) ORDER BY id FOR NO KEY UPDATE;

    UPDATE products AS p
    SET rating = COALESCE((
        SELECT ROUND(AVG(r.score), 2) FROM reviews AS r WHERE r.product_id = p.id
    ), 0)
    WHERE p.id = ANY(product_ids);

    RETURN NULL;
END;
$$;

CREATE OR REPLACE TRIGGER trg_refresh_product_rating
AFTER INSERT OR UPDATE OF score, product_id OR DELETE ON reviews
FOR EACH ROW
EXECUTE FUNCTION refresh_product_rating();

COMMIT;

-- COMMIT и ROLLBACK на временной копии остатков.
BEGIN;
CREATE TEMP TABLE stock_transaction_demo AS
SELECT product_id, 10 AS quantity FROM stock WHERE product_id IN (1, 2);
UPDATE stock_transaction_demo SET quantity = quantity - 2 WHERE product_id = 1;
COMMIT;

BEGIN;
UPDATE stock_transaction_demo SET quantity = quantity - 2 WHERE product_id = 2;
ROLLBACK;

SELECT * FROM stock_transaction_demo ORDER BY product_id;
DROP TABLE stock_transaction_demo;

SELECT seller_revenue(1, DATE '2026-01-01', DATE '2026-04-30') AS seller_1_revenue;

-- Проверяем рабочие таблицы и отменяем демонстрационные изменения.
BEGIN;
UPDATE stock SET quantity = 10 WHERE product_id IN (1, 2);
DO $$
DECLARE
    new_order bigint;
    orders_before bigint;
    audit_before bigint;
    observed_ratings numeric[];
BEGIN
    new_order := place_order(1, 1, ARRAY[2, 1]::bigint[], ARRAY[3, 2]);
    IF (SELECT COUNT(*) FROM order_items WHERE order_id = new_order) <> 2
        OR (SELECT quantity FROM stock WHERE product_id = 1) <> 8
        OR (SELECT quantity FROM stock WHERE product_id = 2) <> 7 THEN
        RAISE EXCEPTION 'Неверные позиции заказа или остатки';
    END IF;

    SELECT COUNT(*) INTO orders_before FROM orders;
    BEGIN
        PERFORM place_order(1, 1, ARRAY[1, 2]::bigint[], ARRAY[1, 11]);
        RAISE EXCEPTION 'Ожидался отказ по нехватке товара';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
    IF (SELECT COUNT(*) FROM orders) <> orders_before
        OR (SELECT quantity FROM stock WHERE product_id = 1) <> 8
        OR (SELECT quantity FROM stock WHERE product_id = 2) <> 7 THEN
        RAISE EXCEPTION 'Отказ изменил заказы или остатки';
    END IF;

    SELECT COUNT(*) INTO audit_before FROM product_price_audit WHERE product_id = 3;
    UPDATE products SET price = price + 100 WHERE id = 3;
    UPDATE products SET title = title || ' (демо)', price = price WHERE id = 3;
    IF (SELECT COUNT(*) FROM product_price_audit WHERE product_id = 3) <> audit_before + 1 THEN
        RAISE EXCEPTION 'Ожидалась ровно одна запись аудита';
    END IF;

    INSERT INTO reviews (user_id, product_id, score) VALUES (1, 1200, 5);
    observed_ratings := ARRAY[(SELECT rating FROM products WHERE id = 1200)];
    UPDATE reviews SET score = 4 WHERE user_id = 1 AND product_id = 1200;
    observed_ratings := observed_ratings || (SELECT rating FROM products WHERE id = 1200);
    INSERT INTO reviews (user_id, product_id, score) VALUES (2, 1200, 5);
    observed_ratings := observed_ratings || (SELECT rating FROM products WHERE id = 1200);

    UPDATE reviews SET product_id = 1199 WHERE user_id = 2 AND product_id = 1200;
    IF (SELECT rating FROM products WHERE id = 1199) <> 5
        OR (SELECT rating FROM products WHERE id = 1200) <> 4 THEN
        RAISE EXCEPTION 'Рейтинг не обновился при переносе отзыва';
    END IF;
    DELETE FROM reviews WHERE (user_id, product_id) IN ((1, 1200), (2, 1199));
    observed_ratings := observed_ratings || (SELECT rating FROM products WHERE id = 1200);
    IF observed_ratings IS DISTINCT FROM ARRAY[5, 4, 4.5, 0]::numeric[] THEN
        RAISE EXCEPTION 'Неверные значения рейтинга: %', observed_ratings;
    END IF;

    RAISE NOTICE 'Заказ %, остатки 8 и 7, отказ атомарен, аудит +1, рейтинг %',
        new_order, observed_ratings;
END;
$$;
ROLLBACK;

SELECT COUNT(*) AS rating_mismatches
FROM products AS p
WHERE p.rating IS DISTINCT FROM COALESCE((
    SELECT ROUND(AVG(r.score), 2) FROM reviews AS r WHERE r.product_id = p.id
), 0);
