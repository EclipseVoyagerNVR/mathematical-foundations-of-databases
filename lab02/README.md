# Лабораторная работа №2. Наполнение базы и базовые выборки

> [К оглавлению](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/main/README.md) · Предыдущая: [ЛР1](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/lab01/lab01/README.md) · Следующая: [ЛР3](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/lab03/lab03/README.md)

Вторая работа заполняет схему согласованными тестовыми данными и показывает
основные приёмы `SELECT`: фильтрацию, сортировку, пагинацию и работу с `NULL`.

## Техническое задание

| № | Пункт ТЗ | Что проверяется | Реализация |
|---:|---|---|---|
| 1 | Наполнить все 13 таблиц согласованными данными | Вставки идут в порядке зависимостей и не конфликтуют между собой | 13 блоков `INSERT` в `lab02.sql` |
| 2 | `products` ≥ 1000 строк | Объём каталога для выборок и сортировок | `generate_series(1, 1200)` |
| 3 | `orders` ≥ 1000 строк | Объём заказов для пагинации | `generate_series(1, 1000)` |
| 4 | Не нарушать внешние ключи и ограничения `CHECK` | Скрипт проходит с `ON_ERROR_STOP=1` | Порядок вставок и допустимые статусы |
| 5 | Блок 1: `DISTINCT` и псевдонимы | Удаление дублей и читаемые заголовки столбцов | Раздел 1 |
| 6 | Блок 2: `AND`, `OR` со скобками | Приоритет логических операторов | Раздел 2 |
| 7 | Блок 3: `BETWEEN` | Попадание в диапазон с границами | Раздел 3 |
| 8 | Блок 4: `IN` | Совпадение со списком значений | Раздел 4 |
| 9 | Блок 5: `ILIKE` | Поиск по шаблону без учёта регистра | Раздел 5 |
| 10 | Блок 6: `IS NULL` и `COALESCE` | Трёхзначная логика и подстановка значения | Раздел 6 |
| 11 | Блок 7: сортировка по двум столбцам | Порядок строк при равных значениях | Раздел 7 |
| 12 | Блок 8: `LIMIT` и `OFFSET` | Постраничный вывод | Раздел 8 |
| 13 | Контрольный запрос количеств | Совпадение числа строк с ожидаемым | Раздел «Проверка» |

## Цель

Получить воспроизводимый набор данных достаточного объёма и освоить базовые
операторы выборки. Крупные таблицы `products` и `orders` должны содержать
не менее 1000 строк.

## Зависимости и запуск

Сначала должна быть выполнена работа 1 ([`../lab01/lab01.sql`](../lab01/lab01.sql)).
Скрипт запускается в базе `marketplace`.

```bash
psql -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab02/lab02.sql
```

Команда выполняется из корня репозитория. `ON_ERROR_STOP=1` останавливает
скрипт при первой ошибке.

## Реализация по пунктам ТЗ

Скрипт `lab02.sql` выполняет наполнение в одной транзакции и проходит цикл:

1. `ROLLBACK` завершает возможную прошлую транзакцию.
2. `BEGIN` открывает новую транзакцию.
3. `TRUNCATE ... RESTART IDENTITY CASCADE` очищает все 13 таблиц и сбрасывает
   счётчики идентификаторов.
4. Вставки идут в порядке зависимостей: справочники → каталог → корзины →
   заказы → платежи → доставки → отзывы.
5. `COMMIT` фиксирует данные.
6. Контрольный запрос выводит количество строк по каждой таблице.

Данные создают функции `generate_series()` и `random()` внутри
`INSERT INTO ... SELECT`. Поэтому не нужно выполнять 1200 отдельных `INSERT`.

Каталог получает 1200 строк. Номер строки `g` задаёт продавца, категорию,
название, описание, цену и признак активности:

```sql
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
```

![Таблица проверки результата SQL](screenshots/sql-01.png)

`RETURNING` показывает строки, созданные этой вставкой в проверочной транзакции. Показаны первые 8 строк из 1200.

В этой работе `products.category_id` совпадает с `products.seller_id`, поэтому
в каждой категории ровно один продавец. Работа 4 перераспределяет товары,
чтобы анализ долей стал содержательным.

Заказы получают 1000 строк. Пользователь и адрес выбираются по остатку от
деления, поэтому внешние ключи всегда указывают на существующие строки.
Статус меняется по кругу из пяти значений:

```sql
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
```

![Таблица проверки результата SQL](screenshots/sql-02.png)

`RETURNING` показывает строки, созданные этой вставкой в проверочной транзакции. Показаны первые 8 строк из 1000.

Позиции заказов строятся от уже вставленных заказов. `CROSS JOIN` даёт по три
строки на заказ, а `JOIN products` подставляет цену из каталога. Итог — 3000
строк:

```sql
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
```

![Таблица проверки результата SQL](screenshots/sql-03.png)

`RETURNING` показывает строки, созданные этой вставкой в проверочной транзакции. Показаны первые 8 строк из 3000.

Оплаты считаются по позициям: `INSERT INTO payments ... SELECT ... GROUP BY
oi.order_id` записывает сумму `quantity * unit_price`. Доставки берут адрес
из заказа, отзывы — первые 500 товаров. Так каждая следующая таблица
опирается на уже заполненную.

### 1. DISTINCT и псевдонимы

**Требование.** Убрать полностью совпадающие строки и задать столбцам
читаемые заголовки.

```sql
SELECT DISTINCT
    title AS product_name,
    price AS product_price,
    is_active AS active
FROM products
ORDER BY product_name
LIMIT 20;
```

![Таблица результата SQL](screenshots/sql-04.png)

Показаны первые 8 строк из 20.

**Что происходит.** `DISTINCT` удаляет дубликаты по всем выбранным столбцам.
Псевдонимы `AS` меняют заголовки результата, и по `product_name` работает
сортировка.

**Результат.** `LIMIT 20` возвращает 20 строк: названия товаров уникальны.

### 2. AND / OR со скобками

**Требование.** Показать приоритет логических операторов и группировку
условий скобками.

```sql
SELECT id, title, price, category_id, is_active
FROM products
WHERE is_active = TRUE
  AND (category_id IN (1, 2, 3) OR price BETWEEN 1000 AND 5000)
ORDER BY price DESC;
```

![Таблица результата SQL](screenshots/sql-05.png)

Показаны первые 8 строк из 427.

**Что происходит.** Условие `is_active = TRUE` обязательно. Внутри скобок
достаточно одного из двух условий: категория из списка или цена в диапазоне.
Без скобок `AND` связал бы только первую альтернативу.

**Результат.** Запрос возвращает только активные товары.

### 3. BETWEEN

**Требование.** Отобрать товары с ценой в заданном диапазоне.

```sql
SELECT id, title, price
FROM products
WHERE price BETWEEN 1000 AND 5000
ORDER BY price ASC;
```

![Таблица результата SQL](screenshots/sql-06.png)

Показаны первые 8 строк из 102.

**Что происходит.** `BETWEEN` включает обе границы и равнозначен условию
`price >= 1000 AND price <= 5000`. Сортировка по возрастанию ставит дешёвые
товары первыми.

**Результат.** В результат попадают товары с ценой от 1000 до 5000 включительно.

### 4. IN

**Требование.** Выбрать товары из нескольких заданных категорий.

```sql
SELECT id, title, category_id
FROM products
WHERE category_id IN (1, 2, 5);
```

![Таблица результата SQL](screenshots/sql-07.png)

Показаны первые 8 строк из 360.

**Что происходит.** `IN` проверяет совпадение с любым значением списка и
заменяет цепочку условий `OR`.

**Результат.** Запрос возвращает товары категорий 1, 2 и 5: «Электроника»,
«Книги», «Ноутбуки».

### 5. ILIKE

**Требование.** Найти товары по фрагменту названия без учёта регистра.

```sql
SELECT id, title
FROM products
WHERE title ILIKE '%телефон%';
```

![Пустой результат запроса](screenshots/sql-08.png)

Фильтр по слову «телефон» вернул 0 строк.

**Что происходит.** `ILIKE` сравнивает без учёта регистра, а `%` заменяет
любую последовательность символов.

**Результат.** Запрос возвращает пустой набор, поскольку генератор использует названия «Товар N», «Книга N», «Куртка N» и «Смартфон модель N». Если заменить шаблон на `'%Смартфон%'`, найдутся 300 товаров.

### 6. IS NULL и COALESCE

**Требование.** Найти товары без описания и подставить текст вместо `NULL`.

```sql
SELECT id, title,
       COALESCE(description, 'нет описания') AS descr
FROM products
WHERE description IS NULL;
```

![Таблица результата SQL](screenshots/select-checks.png)

Показаны первые 8 строк из 240.

**Что происходит.** Условие `g % 5 = 0` при наполнении записывает `NULL`
в `description` у каждого пятого товара. `IS NULL` отбирает такие строки,
а `COALESCE` возвращает первый не-`NULL` аргумент, то есть строку
«нет описания».

**Результат.** В столбце `descr` нет пустых значений.

### 7. Сортировка по двум столбцам

**Требование.** Упорядочить товары по цене, а при равной цене — по названию.

```sql
SELECT id, title, price
FROM products
WHERE is_active = TRUE
ORDER BY price DESC, title ASC;
```

![Таблица результата SQL](screenshots/sql-10.png)

Показаны первые 8 строк из 1080.

**Что происходит.** Первый ключ `price DESC` задаёт основной порядок, второй
`title ASC` разрешает совпадения цен. Порядок строк становится однозначным.

**Результат.** Самые дорогие активные товары идут первыми.

### 8. LIMIT и OFFSET

**Требование.** Вывести вторую страницу результатов по 20 строк.

```sql
SELECT id, title, price
FROM products
WHERE is_active = TRUE
ORDER BY id
LIMIT 20 OFFSET 20;
```

![Таблица результата SQL](screenshots/sql-11.png)

Показаны первые 8 строк из 20.

**Что происходит.** `LIMIT` задаёт размер страницы, `OFFSET` пропускает
первые 20 строк. `ORDER BY id` фиксирует порядок, иначе страницы могут
повторяться и терять строки.

**Результат.** Запрос возвращает ровно 20 строк второй страницы.

### 9. Сверка суммы платежа с позициями заказа

**Требование.** Проверить согласованность денежных данных после генерации.

~~~sql
WITH totals AS (
    SELECT order_id, SUM(quantity * unit_price) AS amount
    FROM order_items
    GROUP BY order_id
)
SELECT COUNT(*) AS payment_mismatches
FROM orders AS o
LEFT JOIN totals AS t ON t.order_id = o.id
LEFT JOIN payments AS p ON p.order_id = o.id
WHERE t.order_id IS NULL
   OR p.order_id IS NULL
   OR p.amount IS DISTINCT FROM t.amount;
~~~

![Таблица результата SQL](screenshots/sql-12.png)

**Что происходит.** Подзапрос пересчитывает сумму по позициям. Затем каждый заказ сопоставляется со своей суммой и платежом. `LEFT JOIN` позволяет увидеть пропущенные позиции и платежи, а `IS DISTINCT FROM` сравнивает значения, учитывая возможный `NULL`.

**Результат.** На заполненной базе `payment_mismatches = 0`. В каждом из 1000 заказов есть позиции и один платёж на их общую сумму.

### 10. Проверка разных значений и объёма тестовых данных

**Требование.** Показать эффект удаления повторов на данных, где они действительно встречаются, и проверить генерацию пустых описаний.

~~~sql
SELECT DISTINCT category_id AS category
FROM products
ORDER BY category;
~~~

![Таблица результата SQL](screenshots/sql-13.png)

Отдельный запрос считает товары без описания.

~~~sql
SELECT COUNT(*) AS products_without_description
FROM products
WHERE description IS NULL;
~~~

![Таблица результата SQL](screenshots/sql-14.png)

**Что происходит.** Идентификаторы категорий повторяются в каталоге, поскольку к каждой категории относятся 120 товаров. Первый запрос оставляет одну строку на категорию. Условие `g % 5 = 0` в генераторе даёт пустое описание у каждого пятого товара.

**Результат.** Первый запрос возвращает 10 категорий из 1200 строк каталога. Второй показывает 240 товаров без описания.

## Результаты

| Таблица | Строк |
|---|---:|
| `users` | 100 |
| `sellers` | 10 |
| `categories` | 10 |
| `products` | 1200 |
| `stock` | 1200 |
| `carts` | 100 |
| `cart_items` | 300 |
| `addresses` | 100 |
| `orders` | 1000 |
| `order_items` | 3000 |
| `payments` | 1000 |
| `reviews` | 500 |
| `deliveries` | 1000 |

- Наполнение выполнено без нарушения внешних ключей и проверок `CHECK`.
- `products` — 1200 строк, `orders` — 1000 строк, `order_items` — 3000 строк.
- Все восемь блоков выборок выполнены в PostgreSQL 18.6.
- `LIMIT 20 OFFSET 20` возвращает ровно 20 строк второй страницы.
- `ILIKE '%телефон%'` возвращает пустой результат из-за набора названий
  «Товар N», «Книга N», «Куртка N», «Смартфон модель N».

## Проверка

Контрольный запрос в конце скрипта возвращает 13 строк:

```sql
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
```

![Таблица результата SQL](screenshots/row-counts.png)

Ожидается 13 строк: `sellers` и `categories` — по 10, `users`, `carts`
и `addresses` — по 100, `cart_items` — 300, `reviews` — 500, `orders`,
`payments` и `deliveries` — по 1000, `products` и `stock` — по 1200,
`order_items` — 3000.

Совпадение всех 13 значений подтверждает пункты ТЗ 1–4. Тексты восьми запросов приведены в разделе «Реализация по пунктам ТЗ».

## Ограничения

- `random()` делает цены и остатки недетерминированными. Структура данных
  и количество строк воспроизводимы, конкретные значения — нет.
- `TRUNCATE ... RESTART IDENTITY CASCADE` удаляет все данные. Не запускайте
  скрипт в базе, которую нужно сохранить.
- В текущей схеме статус доставки `pending` разрешён. Если в вашей копии
  ограничение `chk_deliveries_status` его запрещает, замените `pending`
  на `created`.
- Восемь блоков выборок описаны в отчёте. Сам `lab02.sql` заканчивается
  контрольным запросом количеств.
- После работы 4 часть данных меняется: даты заказов и распределение товаров
  по продавцам.

## Файлы

- [`lab02.sql`](lab02.sql) — наполнение и контрольный запрос количеств.
- [Отчёт по ЛР1](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/lab01/lab01/README.md) — предыдущая работа.
- [Корневой README.md](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/main/README.md) — оглавление курса.
