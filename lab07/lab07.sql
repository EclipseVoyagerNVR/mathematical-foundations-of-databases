-- Лабораторная работа №7. Итоговый проект маркетплейса.
-- Запускать через psql. Повторный запуск пересоздаёт схему marketplace_final.
\set ON_ERROR_STOP on
DROP SCHEMA IF EXISTS marketplace_final CASCADE;
CREATE SCHEMA marketplace_final;
SET search_path = marketplace_final;
SET TIME ZONE 'UTC';

\ir ../lab01/lab01.sql
SELECT setseed(0.42);
\ir ../lab02/lab02.sql
\ir ../lab03/lab03.sql
\ir ../lab04/lab04.sql
\ir ../lab05/lab05.sql
\ir ../lab06/lab06.sql

BEGIN;

-- Дополняем сводку по категориям средним рейтингом оценённых товаров.
CREATE OR REPLACE VIEW v_category_stats AS
SELECT c.id AS category_id, c.name AS category_name, c.parent_id,
       COUNT(p.id) AS product_count, ROUND(AVG(p.price), 2) AS avg_price,
       MIN(p.price) AS min_price, MAX(p.price) AS max_price,
       ROUND(AVG(NULLIF(p.rating, 0)), 2) AS avg_rating
FROM categories AS c
LEFT JOIN products AS p ON p.category_id = c.id
GROUP BY c.id;

-- Начальные данные для демонстрации атомарного оформления заказа.
UPDATE stock SET quantity = GREATEST(quantity, 3) WHERE product_id IN (1, 2);
SELECT place_order(1, 1, ARRAY[1, 2]::bigint[], ARRAY[2, 3]) AS final_order_id
\gset
UPDATE orders SET created_at = TIMESTAMPTZ '2026-04-30 12:00:00+00'
WHERE id = :final_order_id;

UPDATE products SET price = price + 100 WHERE id = 3;

CREATE MATERIALIZED VIEW mv_category_sales AS
SELECT c.id AS category_id, c.name AS category_name,
       COUNT(DISTINCT o.id) AS orders_count,
       COALESCE(SUM(oi.quantity * oi.unit_price) FILTER (WHERE o.id IS NOT NULL), 0) AS revenue
FROM categories AS c
LEFT JOIN products AS p ON p.category_id = c.id
LEFT JOIN order_items AS oi ON oi.product_id = p.id
LEFT JOIN orders AS o ON o.id = oi.order_id AND o.status IN ('paid', 'delivered')
GROUP BY c.id;

CREATE UNIQUE INDEX mv_category_sales_pk ON mv_category_sales (category_id);

COMMIT;

REFRESH MATERIALIZED VIEW CONCURRENTLY mv_category_sales;

-- Словарь данных из каталога, с фактическими типами и значениями DEFAULT.
SELECT table_name, ordinal_position, column_name, data_type, is_nullable, column_default
FROM information_schema.columns
WHERE table_schema = current_schema()
ORDER BY table_name, ordinal_position;

SELECT constraint_type, COUNT(*) AS constraint_count
FROM information_schema.table_constraints
WHERE table_schema = current_schema()
  AND constraint_type IN ('PRIMARY KEY', 'FOREIGN KEY', 'UNIQUE', 'CHECK')
  AND constraint_name NOT IN (
      SELECT conname
      FROM pg_constraint
      WHERE connamespace = current_schema()::regnamespace AND contype = 'n'
  )
GROUP BY constraint_type
ORDER BY constraint_type;

SELECT id, status, created_at
FROM orders WHERE id = :final_order_id;

SELECT * FROM v_category_stats ORDER BY category_id;
SELECT * FROM v_seller_revenue ORDER BY total_revenue DESC, seller_id;
SELECT * FROM mv_category_sales ORDER BY revenue DESC, category_id;

-- Проверяем целостность итоговой сборки. Любая ошибка останавливает psql.
DO $$
BEGIN
    IF (SELECT COUNT(*) FROM information_schema.tables
        WHERE table_schema = current_schema() AND table_type = 'BASE TABLE') <> 14
        OR (SELECT COUNT(*) FROM pg_constraint
            WHERE connamespace = current_schema()::regnamespace
              AND contype IN ('p', 'f', 'u', 'c') AND convalidated) <> 53
        OR (SELECT COUNT(*) FROM products) <> 1200
        OR (SELECT COUNT(*) FROM orders) <> 1001
        OR (SELECT COUNT(*) FROM order_items) <> 3002
        OR (SELECT COUNT(*) FROM reviews) <> 500
        OR (SELECT COUNT(*) FROM product_price_audit) <> 1
        OR (SELECT COUNT(*) FROM v_products_without_reviews) <> 700
        OR (SELECT COUNT(*) FROM mv_category_sales) <> 10 THEN
        RAISE EXCEPTION 'Итоговые объекты или контрольные количества не совпадают';
    END IF;

    IF EXISTS (
        SELECT 1 FROM products AS p
        WHERE p.rating IS DISTINCT FROM COALESCE((
            SELECT ROUND(AVG(r.score), 2) FROM reviews AS r WHERE r.product_id = p.id
        ), 0)
    ) THEN
        RAISE EXCEPTION 'Обнаружено расхождение рейтинга';
    END IF;

    IF EXISTS (
        SELECT 1 FROM payments AS pay
        JOIN order_items AS oi ON oi.order_id = pay.order_id
        GROUP BY pay.id
        HAVING pay.amount <> SUM(oi.quantity * oi.unit_price)
    ) THEN
        RAISE EXCEPTION 'Сумма платежа отличается от суммы его заказа';
    END IF;
END;
$$;

SELECT (SELECT COUNT(*) FROM products) AS products,
       (SELECT COUNT(*) FROM orders) AS orders,
       (SELECT COUNT(*) FROM order_items) AS order_items,
       (SELECT COUNT(*) FROM reviews) AS reviews,
       (SELECT SUM(revenue) FROM mv_category_sales) AS category_revenue;

RESET search_path;
RESET TIME ZONE;
