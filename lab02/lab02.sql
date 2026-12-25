-- =========================================================
-- Лабораторная работа №2
-- Наполнение БД маркетплейса тестовыми данными
-- =========================================================

ROLLBACK;
BEGIN;
-- 1. Очистка таблиц перед повторным заполнением
TRUNCATE TABLE
    deliveries,
    reviews,
    payments,
    order_items,
    orders,
    cart_items,
    carts,
    stock,
    products,
    categories,
    sellers,
    addresses,
    users
RESTART IDENTITY CASCADE;


-- 2. Пользователи
INSERT INTO users
    (email, password_hash, first_name, last_name)
SELECT
    'user' || g || '@marketplace.ru',
    'hash_' || g,
    'Имя' || g,
    'Фамилия' || g
FROM generate_series(1, 100) AS g;


-- 3. Продавцы
INSERT INTO sellers (owner_user_id, name)
SELECT
    g,
    'Продавец ' || g
FROM generate_series(1, 10) AS g;


-- 4. Категории
INSERT INTO categories (name, parent_id)
VALUES
    ('Электроника', NULL),
    ('Книги', NULL),
    ('Одежда', NULL),
    ('Смартфоны', 1),
    ('Ноутбуки', 1),
    ('Художественная литература', 2),
    ('Обувь', 3),
    ('Аксессуары', 3),
    ('Бытовая техника', NULL),
    ('Спорт', NULL);


-- 5. Товары — 1200 записей
INSERT INTO products
    (seller_id, category_id, title, description, price, is_active)
SELECT
    ((g - 1) % 10) + 1,
    ((g - 1) % 10) + 1,
    CASE
        WHEN g % 4 = 0 THEN 'Смартфон модель '
        WHEN g % 4 = 1 THEN 'Книга '
        WHEN g % 4 = 2 THEN 'Куртка '
        ELSE 'Товар '
    END || g,
    CASE
        WHEN g % 5 = 0 THEN NULL
        ELSE 'Описание тестового товара №' || g
    END,
    (1000 + random() * 49000)::numeric(12,2),
    (g % 10 <> 0)
FROM generate_series(1, 1200) AS g;


-- 6. Остатки товаров
INSERT INTO stock (product_id, quantity)
SELECT
    id,
    (random() * 100)::integer
FROM products;


-- 7. Адреса пользователей
INSERT INTO addresses (user_id, city, street, house)
SELECT
    g,
    CASE
        WHEN g % 3 = 0 THEN 'Москва'
        WHEN g % 3 = 1 THEN 'Санкт-Петербург'
        ELSE 'Казань'
    END,
    'Улица ' || g,
    (g % 100 + 1)::text
FROM generate_series(1, 100) AS g;


-- 8. Корзины
INSERT INTO carts (user_id, status)
SELECT
    g,
    CASE
        WHEN g % 3 = 0 THEN 'ordered'
        WHEN g % 3 = 1 THEN 'active'
        ELSE 'abandoned'
    END
FROM generate_series(1, 100) AS g;


-- 9. Позиции корзин
INSERT INTO cart_items (cart_id, product_id, quantity)
SELECT
    g,
    ((g * 7 + n * 13 - 1) % 1200) + 1,
    (n % 4) + 1
FROM generate_series(1, 100) AS g
CROSS JOIN generate_series(1, 3) AS n;


-- 10. Заказы — 1000 записей
INSERT INTO orders (user_id, address_id, status)
SELECT
    ((g - 1) % 100) + 1,
    ((g - 1) % 100) + 1,
    CASE
        WHEN g % 5 = 0 THEN 'delivered'
        WHEN g % 5 = 1 THEN 'shipped'
        WHEN g % 5 = 2 THEN 'processing'
        WHEN g % 5 = 3 THEN 'paid'
        ELSE 'new'
    END
FROM generate_series(1, 1000) AS g;


-- 11. Позиции заказов
-- В каждом заказе будет по три разных товара
INSERT INTO order_items
    (order_id, product_id, quantity, unit_price)
SELECT
    o.id,
    p.id,
    ((o.id + n) % 4) + 1,
    p.price
FROM orders AS o
CROSS JOIN generate_series(1, 3) AS n
JOIN products AS p
    ON p.id = ((o.id * 3 + n * 17 - 1) % 1200) + 1;


-- 12. Оплаты — сумма рассчитывается по позициям заказа
INSERT INTO payments (order_id, amount, status)
SELECT
    oi.order_id,
    SUM(oi.quantity * oi.unit_price),
    'paid'
FROM order_items AS oi
GROUP BY oi.order_id;


-- 13. Доставки
INSERT INTO deliveries
    (order_id, address_id, status, tracking_number)
SELECT
    o.id,
    o.address_id,
    CASE
        WHEN o.status = 'delivered' THEN 'delivered'
        WHEN o.status = 'shipped' THEN 'shipped'
        ELSE 'pending'
    END,
    'TRACK-' || o.id
FROM orders AS o
WHERE o.address_id IS NOT NULL;


-- 14. Отзывы
INSERT INTO reviews (user_id, product_id, score, comment)
SELECT
    ((g - 1) % 100) + 1,
    g,
    (g % 5) + 1,
    CASE
        WHEN g % 4 = 0 THEN NULL
        ELSE 'Тестовый отзыв №' || g
    END
FROM generate_series(1, 500) AS g;

COMMIT;
-- Проверка количества записей
SELECT 'users' AS table_name, COUNT(*) AS records FROM users
UNION ALL
SELECT 'sellers', COUNT(*) FROM sellers
UNION ALL
SELECT 'categories', COUNT(*) FROM categories
UNION ALL
SELECT 'products', COUNT(*) FROM products
UNION ALL
SELECT 'stock', COUNT(*) FROM stock
UNION ALL
SELECT 'carts', COUNT(*) FROM carts
UNION ALL
SELECT 'cart_items', COUNT(*) FROM cart_items
UNION ALL
SELECT 'addresses', COUNT(*) FROM addresses
UNION ALL
SELECT 'orders', COUNT(*) FROM orders
UNION ALL
SELECT 'order_items', COUNT(*) FROM order_items
UNION ALL
SELECT 'payments', COUNT(*) FROM payments
UNION ALL
SELECT 'reviews', COUNT(*) FROM reviews
UNION ALL
SELECT 'deliveries', COUNT(*) FROM deliveries
ORDER BY records ASC;
