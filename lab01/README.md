# Лабораторная работа №1. Проектирование схемы маркетплейса

> [К оглавлению](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/main/README.md) · Следующая: [ЛР2](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/lab02/lab02/README.md)

Сначала я спроектировал схему маркетплейса. В ней отдельно хранятся пользователи, каталог, заказы и связанные с ними данные. В следующих работах я заполняю эту схему и добавляю запросы, функции и индексы.

## Цель лабораторной работы

Спроектировать схему в третьей нормальной форме и создать 13 таблиц. Целостность данных обеспечивают первичные и внешние ключи, ограничения `NOT NULL`, `UNIQUE` и `CHECK`. Отдельно задаются значения `DEFAULT` и правила `ON DELETE` и `ON UPDATE`.

## Техническое задание

| № | Пункт ТЗ | Что проверяется | Реализация |
|---:|---|---|---|
| 1 | 13 таблиц предметной области | Число таблиц и их назначение | 13 таблиц, список и `DROP`-блок в [§1](#1-тринадцать-таблиц) |
| 2 | Третья нормальная форма | Нет дублирования данных продавца и категории | `products` хранит только `seller_id` и `category_id` ([§2](#2-третья-нормальная-форма)) |
| 3 | Первичные ключи | Ключ в каждой таблице; суррогатные и составные | `users.id`, `PRIMARY KEY (order_id, product_id)` ([§3](#3-первичные-ключи)) |
| 4 | Внешние ключи и правила `ON DELETE`/`ON UPDATE` | 18 внешних ключей; правила `RESTRICT`, `CASCADE`, `SET NULL` | `categories.parent_id`, `orders.address_id` ([§4](#4-внешние-ключи-и-правила-on-delete-и-on-update)) |
| 5 | Ограничения `NOT NULL`, `UNIQUE`, `CHECK`, `DEFAULT` | Обязательность, уникальность, логические проверки, значения по умолчанию | `reviews`: `UNIQUE (user_id, product_id)`, `CHECK (score BETWEEN 1 AND 5)` ([§5](#5-ограничения-not-null-unique-check-и-default)) |
| 6 | Идемпотентный скрипт | Повторный запуск на чистой базе | `ROLLBACK` и `DROP TABLE IF EXISTS ... CASCADE` ([§6](#6-идемпотентный-скрипт)) |

## Зависимости и запуск

Нужен PostgreSQL 18.x и пустая база `marketplace`.

```bash
createdb marketplace
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab01/lab01.sql
```

Команда выполняется из корня репозитория.

Флаг `ON_ERROR_STOP=1` останавливает выполнение при первой ошибке.

Скрипт идемпотентен. В начале стоит `ROLLBACK`, затем `DROP TABLE IF EXISTS ... CASCADE`
в порядке, обратном зависимостям. Повторный запуск не требует ручной очистки базы.

## Реализация по пунктам ТЗ

### 1. Тринадцать таблиц

**Требование.** Схема содержит 13 таблиц. Таблицы создаются в порядке зависимостей:
сначала справочники, затем объекты, которые на них ссылаются.

```sql
ROLLBACK;
DROP TABLE IF EXISTS deliveries CASCADE;
DROP TABLE IF EXISTS reviews CASCADE;
DROP TABLE IF EXISTS payments CASCADE;
DROP TABLE IF EXISTS order_items CASCADE;
DROP TABLE IF EXISTS orders CASCADE;
DROP TABLE IF EXISTS cart_items CASCADE;
DROP TABLE IF EXISTS carts CASCADE;
DROP TABLE IF EXISTS stock CASCADE;
DROP TABLE IF EXISTS products CASCADE;
DROP TABLE IF EXISTS categories CASCADE;
DROP TABLE IF EXISTS sellers CASCADE;
DROP TABLE IF EXISTS addresses CASCADE;
DROP TABLE IF EXISTS users CASCADE;
```

![Таблица проверки результата SQL](screenshots/sql-01.png)

Проверка после удаления таблиц в отдельной учебной схеме.

**Что происходит.** Скрипт откатывает незавершённую транзакцию и удаляет таблицы, если они уже существуют. Дочерние таблицы удаляются раньше родительских. Затем скрипт создаёт схему заново.

**Результат.** Созданы 13 таблиц: `users`, `sellers`, `categories`, `products`, `stock`,
`carts`, `cart_items`, `addresses`, `orders`, `order_items`, `payments`, `reviews`,
`deliveries`.

### 2. Третья нормальная форма

**Требование.** Данные продавца и категории не дублируются в строках товара.
В карточке товара есть ссылки на продавца и категорию. Данные продавца и название категории хранятся в соответствующих справочниках.

```sql
CREATE TABLE products (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    seller_id BIGINT NOT NULL,
    category_id BIGINT NOT NULL,
    title TEXT NOT NULL,
    description TEXT,
    price NUMERIC(12,2) NOT NULL,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT fk_products_seller
        FOREIGN KEY (seller_id)
        REFERENCES sellers(id)
        ON DELETE RESTRICT
        ON UPDATE CASCADE,
    CONSTRAINT fk_products_category
        FOREIGN KEY (category_id)
        REFERENCES categories(id)
        ON DELETE RESTRICT
        ON UPDATE CASCADE,
    CONSTRAINT chk_products_price
        CHECK (price > 0)
);
```

![Таблица проверки результата SQL](screenshots/sql-02.png)

Столбцы таблицы `products` после создания.

**Что происходит.** Название и описание продавца хранятся один раз в `sellers`,
название категории — один раз в `categories`. Товар ссылается на них по ключу.
Изменение названия магазина затрагивает одну строку в `sellers`, а не все его товары.

**Результат.** Атрибуты базовых сущностей хранятся отдельно, а ключи задают связи между таблицами. Для позиций заказа цена относится к конкретной покупке и зависит от пары «заказ и товар».

### 3. Первичные ключи

**Требование.** Каждая таблица имеет первичный ключ. В большинстве таблиц ключ
суррогатный, в ассоциативных таблицах — составной.

```sql
CREATE TABLE users (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    first_name TEXT NOT NULL,
    last_name TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
```

![Таблица проверки результата SQL](screenshots/sql-03.png)

Столбцы таблицы `users` после создания.

**Что происходит.** `BIGINT GENERATED ALWAYS AS IDENTITY` создаёт суррогатный ключ.
Ключ не зависит от бизнес-атрибутов и остаётся стабильным.

```sql
CREATE TABLE order_items (
    order_id BIGINT NOT NULL,
    product_id BIGINT NOT NULL,
    quantity INTEGER NOT NULL,
    unit_price NUMERIC(12,2) NOT NULL,
    PRIMARY KEY (order_id, product_id),
    CONSTRAINT fk_order_items_order
        FOREIGN KEY (order_id)
        REFERENCES orders(id)
        ON DELETE CASCADE
        ON UPDATE CASCADE,
    CONSTRAINT fk_order_items_product
        FOREIGN KEY (product_id)
        REFERENCES products(id)
        ON DELETE RESTRICT
        ON UPDATE CASCADE,
    CONSTRAINT chk_order_items_quantity
        CHECK (quantity > 0),
    CONSTRAINT chk_order_items_price
        CHECK (unit_price > 0)
);
```

![Таблица проверки результата SQL](screenshots/sql-04.png)

Ограничения `order_items`, включая составной первичный ключ.

**Что происходит.** В `order_items` первичный ключ составной: `(order_id, product_id)`.
Он запрещает две строки с одним товаром в одном заказе.

**Результат.** Определены 13 первичных ключей. В `stock` столбец `product_id`
одновременно является первичным и внешним ключом.

### 4. Внешние ключи и правила ON DELETE и ON UPDATE

**Требование.** Внешние ключи связывают таблицы и задают поведение при удалении
и изменении родительской строки.

```sql
CREATE TABLE categories (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent_id BIGINT,
    name TEXT NOT NULL UNIQUE,
    CONSTRAINT fk_categories_parent
        FOREIGN KEY (parent_id)
        REFERENCES categories(id)
        ON DELETE RESTRICT
        ON UPDATE CASCADE
);
```

![Таблица проверки результата SQL](screenshots/sql-05.png)

Определения ограничений категории после создания таблицы.

**Что происходит.** `parent_id` ссылается на ту же таблицу `categories`. Так строится
иерархия категорий. `RESTRICT` не даёт удалить категорию, если на неё ссылается дочерняя категория. `ON UPDATE CASCADE` переносит новое значение ключа во внешнюю ссылку.

Фрагмент таблицы `orders`:

```sql
    CONSTRAINT fk_orders_address
        FOREIGN KEY (address_id)
        REFERENCES addresses(id)
        ON DELETE SET NULL
        ON UPDATE CASCADE,
```

![Таблица проверки результата SQL](screenshots/sql-06.png)

Определение `fk_orders_address` из каталога PostgreSQL.

**Что происходит.** При удалении адреса заказ сохраняется, а `address_id` становится
`NULL`.

Правила выбраны осознанно:

- заказы не удаляются вместе с пользователем (`RESTRICT`) — история покупок сохраняется;
- адреса и отзывы удаляются вместе с пользователем (`CASCADE`);
- позиции заказа и платежи удаляются вместе с заказом (`CASCADE`);
- товар нельзя удалить, пока на него ссылаются позиции заказа (`RESTRICT`).

**Результат.** Определены 18 внешних ключей. Скрипт задаёт ограничения внутри
`CREATE TABLE`, отдельные команды `ALTER TABLE` не нужны.

### 5. Ограничения NOT NULL, UNIQUE, CHECK и DEFAULT

**Требование.** Ограничения проверяют обязательность значений, уникальность,
логические условия и значения по умолчанию.

```sql
CREATE TABLE reviews (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id BIGINT NOT NULL,
    product_id BIGINT NOT NULL,
    score INTEGER NOT NULL,
    comment TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT fk_reviews_user
        FOREIGN KEY (user_id)
        REFERENCES users(id)
        ON DELETE CASCADE
        ON UPDATE CASCADE,
    CONSTRAINT fk_reviews_product
        FOREIGN KEY (product_id)
        REFERENCES products(id)
        ON DELETE CASCADE
        ON UPDATE CASCADE,
    CONSTRAINT uq_reviews_user_product
        UNIQUE (user_id, product_id),
    CONSTRAINT chk_reviews_score
        CHECK (score BETWEEN 1 AND 5)
);
```

![Таблица проверки результата SQL](screenshots/sql-07.png)

Ограничения отзывов после создания таблицы.

**Что происходит.** `NOT NULL` требует значение в обязательных столбцах.
`uq_reviews_user_product` разрешает пользователю только один отзыв на товар.
`chk_reviews_score` ограничивает оценку диапазоном от 1 до 5.
`DEFAULT now()` заполняет дату создания.

**Результат.** Проверки `CHECK` покрывают цены, количества, оценки и допустимые
статусы заказов, платежей, корзин и доставок.

### 6. Идемпотентный скрипт

**Требование.** Повторный запуск на чистой базе проходит без ручной очистки
и без ошибок.

```sql
ROLLBACK;
DROP TABLE IF EXISTS deliveries CASCADE;
DROP TABLE IF EXISTS reviews CASCADE;
-- ... остальные 11 таблиц в обратном порядке зависимостей
DROP TABLE IF EXISTS users CASCADE;
```

![Таблица проверки результата SQL](screenshots/sql-08.png)

После повторного запуска полного DDL-скрипта схема снова содержит 13 таблиц.

**Что происходит.** `DROP TABLE IF EXISTS` не выдаёт ошибку, если таблицы ещё нет.
`ROLLBACK` завершает незавершённую транзакцию перед удалением. Поэтому скрипт
работает и на пустой базе, и на базе с таблицами прошлого запуска.

**Результат.** Скрипт выполнен в PostgreSQL 18.6; повторный запуск не требует
ручной очистки базы.

### 7. Связи категории, товара и заказа

**Требование.** Показать, как отдельные таблицы образуют цепочку от каталога до покупки.

~~~sql
CREATE TABLE stock (
    product_id BIGINT PRIMARY KEY,

    quantity INTEGER NOT NULL DEFAULT 0,

    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT fk_stock_product
        FOREIGN KEY (product_id)
        REFERENCES products(id)
        ON DELETE CASCADE
        ON UPDATE CASCADE,

    CONSTRAINT chk_stock_quantity
        CHECK (quantity >= 0)
);
~~~

![Таблица проверки результата SQL](screenshots/sql-09.png)

Ключи склада и проверка неотрицательного остатка.

**Что происходит.** Связь продавца с товарами задаёт `products.seller_id`, а связь категории с товарами — `products.category_id`. Связь между заказами и товарами проходит через `order_items`: один заказ включает много товаров, а один товар входит в разные заказы. Для склада ключ `product_id` одновременно является ссылкой на каталог и первичным ключом, поэтому у товара бывает максимум одна строка остатка. Ограничение `CHECK` разрешает нулевой и положительный остаток.

**Результат.** Каталог и заказы можно соединить по ключам. Остатки хранятся отдельно, а цена покупки остаётся в `order_items.unit_price`.

### 8. Проверка ограничений на конкретных примерах

**Требование.** Проверить действие значений по умолчанию и правил внешнего ключа на одной операции удаления.

~~~sql
BEGIN;

INSERT INTO users (email, password_hash, first_name, last_name)
VALUES ('report-check@example.invalid', 'demo', 'Иван', 'Иванов');

INSERT INTO addresses (user_id, city, street, house)
SELECT id, 'Москва', 'Учебная', '1'
FROM users
WHERE email = 'report-check@example.invalid';

INSERT INTO orders (user_id, address_id)
SELECT user_id, id FROM addresses
WHERE city = 'Москва' AND street = 'Учебная' AND house = '1';

DELETE FROM addresses
WHERE city = 'Москва' AND street = 'Учебная' AND house = '1';

SELECT o.status, o.address_id IS NULL AS address_cleared
FROM orders AS o
JOIN users AS u ON u.id = o.user_id
WHERE u.email = 'report-check@example.invalid';

ROLLBACK;
~~~

![Таблица результата SQL](screenshots/address-check.png)

**Что происходит.** Пример рассчитан на свежую схему ЛР1. При вставке заказа `DEFAULT` назначает статус `new`. После удаления адреса внешний ключ `ON DELETE SET NULL` оставляет заказ в таблице и устанавливает `address_id` в `NULL`. В соседних примерах ограничения `CHECK` запрещают отрицательный остаток и оценку выше пяти. Внешний ключ требует, чтобы пользователь заказа существовал.

**Результат.** Запрос возвращает статус `new` и `address_cleared = true`. `ROLLBACK` отменяет изменения тестовой транзакции.

## Результаты

- Созданы 13 таблиц.
- Определены 13 первичных ключей и 18 внешних ключей.
- Схема приведена к 1НФ, 2НФ и 3НФ.
- Проверки `CHECK` покрывают цены, количества, оценки и допустимые статусы.
- Скрипт выполнен в PostgreSQL 18.6; повторный запуск не требует ручной очистки.

## Проверка

```sql
SELECT table_name
FROM information_schema.tables
WHERE table_schema = 'public'
ORDER BY table_name;
```

![Таблица результата SQL](screenshots/schema.png)

Ожидается 13 строк: `addresses`, `cart_items`, `carts`, `categories`, `deliveries`,
`order_items`, `orders`, `payments`, `products`, `reviews`, `sellers`, `stock`, `users`.

Полезно также проверить ключи и ограничения:

```sql
SELECT table_name, constraint_type, COUNT(*)
FROM information_schema.table_constraints
WHERE table_schema = 'public'
GROUP BY table_name, constraint_type
ORDER BY table_name, constraint_type;
```

![Таблица результата SQL](screenshots/sql-12.png)

Показаны первые 8 строк из 44.

## Ограничения

- Схема создаётся пустой. Данные добавляет [lab02.sql](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/lab02/lab02/lab02.sql).
- Кроме первичных и уникальных ключей индексы не создаются. Индексы под запросы
  добавлены в [lab06.sql](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/lab06/lab06/lab06.sql).
- `DROP TABLE ... CASCADE` уничтожает данные. Это допустимо только в учебной базе.
- Допустимые статусы доставки: `pending`, `created`, `shipped`, `in_transit`,
  `delivered`, `cancelled`.
- Схема не проверяет бизнес-правила, которые требуют нескольких таблиц.
  Например, достаточно ли товара для заказа, проверяет функция `place_order` в
  [lab05.sql](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/lab05/lab05/lab05.sql).

## Файлы

| Файл | Содержание |
|---|---|
| [`lab01.sql`](lab01.sql) | DDL-скрипт: 13 таблиц, ключи и ограничения |
| [`МобдЛаб1.png`](МобдЛаб1.png) | ER-диаграмма предметной области |
| [Корневой README.md](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/main/README.md) | Оглавление курса |
