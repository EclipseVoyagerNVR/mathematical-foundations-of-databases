# Лабораторная работа №6. JSONB и индексы

> [К оглавлению](https://github.com/EclipseVoyagerNVR/mathematical-foundations-of-databases/blob/main/README.md)

## Цель лабораторной работы

Хранить характеристики разных категорий товаров в `JSONB` и оценить влияние B-tree и GIN на чтение и запись.

## Техническое задание и реализация

| Задача | Реализация |
| --- | --- |
| Заполнить характеристики каталога | `products.attributes` и `jsonb_build_object`, набор полей зависит от категории |
| Сделать выборки по содержимому | `->`, `->>`, `#>>`, `?` и `@>` |
| Сравнить планы по четырём запросам | Одинаковые запросы до и после добавления индексов, `EXPLAIN (ANALYZE, BUFFERS)` при отключённом JIT |
| Оценить стоимость записи | Вставка 50 000 одинаково сгенерированных строк в пустую временную таблицу в двух конфигурациях |
| Измерить размер индексов | `pg_relation_size` выводит размер каждого добавленного индекса |

## Зависимости и запуск

После ЛР1–5 выполнить из корня репозитория через `psql`. Скрипт использует `\gexec` для повторного выполнения одних и тех же запросов.

~~~bash
psql -X -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab06/lab06.sql
~~~

Если базы ещё нет, создать её и последовательно запустить сценарии этой ветки из корня репозитория.

~~~bash
createdb -U postgres marketplace
psql -X -U postgres -d marketplace -v ON_ERROR_STOP=1 -f lab01/lab01.sql -f lab02/lab02.sql -f lab03/lab03.sql -f lab04/lab04.sql -f lab05/lab05.sql -f lab06/lab06.sql
~~~

## Реализация по пунктам ТЗ

### 1. Формирование характеристик товара

**Требование.** В одном каталоге хранить разные наборы характеристик для смартфонов, ноутбуков, книг и других товаров.

~~~sql
ALTER TABLE products ADD COLUMN IF NOT EXISTS attributes jsonb NOT NULL DEFAULT '{}'::jsonb;

-- Обновляем профиль только у товаров без характеристик.
UPDATE products AS p
SET attributes = CASE c.name
    WHEN 'Смартфоны' THEN jsonb_build_object(
        'brand', 'Марка ' || (p.id / 10 % 6 + 1),
        'screen_inches', 6.1 + (p.id / 10 % 5) * 0.1,
        'storage_gb', (ARRAY[64, 128, 256, 512])[(p.id / 10 % 4)::integer + 1],
        'dimensions', jsonb_build_object('width_mm', 70 + p.id % 9, 'height_mm', 150 + p.id % 13)
    )
    WHEN 'Ноутбуки' THEN jsonb_build_object(
        'ram_gb', (ARRAY[8, 16, 32])[(p.id / 10 % 3)::integer + 1],
        'processor', 'Модель ' || (p.id / 10 % 8 + 1)
    )
    WHEN 'Книги' THEN jsonb_build_object(
        'author', 'Автор ' || (p.id / 10 % 20 + 1), 'pages', 100 + p.id % 500, 'year', 2000 + p.id % 26
    )
    WHEN 'Художественная литература' THEN jsonb_build_object(
        'author', 'Автор ' || (p.id / 10 % 20 + 1), 'pages', 100 + p.id % 500, 'year', 2000 + p.id % 26
    )
    ELSE jsonb_build_object('weight_g', 100 + p.id % 2000, 'material', 'ткань')
END || jsonb_build_object('color', CASE WHEN p.id / 10 % 17 = 0 THEN 'black' ELSE 'white' END)
FROM categories AS c
WHERE c.id = p.category_id AND p.attributes = '{}'::jsonb;
~~~

![Таблица проверки результата SQL](screenshots/sql-01.png)

Контроль заполнения JSONB по категориям после выполнения обновления.

**Что происходит.** Столбец `attributes` имеет тип `jsonb` и значение по умолчанию `{}`. `CASE` выбирает структуру документа по названию категории. `jsonb_build_object` создаёт объект, а оператор `||` добавляет цвет. У смартфона габариты образуют вложенный объект. Обновляются только строки с пустым документом.

**Результат.** Заполнено 1200 документов. У 240 товаров есть ключ `author`, у 79 цвет равен `black`.

### 2. Извлечение и поиск полей JSONB

**Требование.** Получить отдельные характеристики и отобрать товары по наличию ключа или по значению.

~~~sql
SELECT id, attributes -> 'screen_inches' AS screen_json,
       attributes ->> 'brand' AS brand, (attributes ->> 'storage_gb')::integer AS storage_gb,
       attributes #>> '{dimensions,width_mm}' AS width_mm
FROM products
WHERE attributes ? 'dimensions'
ORDER BY id
LIMIT 8;
~~~

![Таблица результата SQL](screenshots/jsonb.png)

Отдельный запрос считает заполненные документы и совпадения по ключу и цвету.

~~~sql
SELECT COUNT(*) FILTER (WHERE attributes <> '{}'::jsonb) AS products_with_attributes,
       COUNT(*) FILTER (WHERE attributes ? 'author') AS products_with_author,
       COUNT(*) FILTER (WHERE attributes @> '{"color": "black"}') AS black_products
FROM products;
~~~

![Таблица результата SQL](screenshots/sql-03.png)

**Что происходит.** Диагональ экрана извлекаю через `->`, поэтому она остаётся значением JSONB. `->>` возвращает текст, и значение объёма памяти привожу к `integer`. Для ширины корпуса `#>>` проходит по вложенному пути. `?` проверяет наличие ключа, а `@>` — наличие нужного фрагмента внутри документа.

**Результат.** Скрипт показывает до восьми смартфонов с характеристиками и отдельно считает документы с автором и чёрным цветом.

### 3. Контрольные запросы и методика замеров

**Требование.** Сравнить одинаковые фильтры на тех же данных до и после добавления индексов.

~~~sql
CREATE TEMP TABLE plan_queries (id integer, query text);
INSERT INTO plan_queries VALUES
    (1, 'SELECT id, title, price FROM products WHERE category_id = 4 AND price BETWEEN 15000 AND 17000'),
    (2, 'SELECT order_id, quantity FROM order_items WHERE product_id = 1'),
    (3, 'SELECT score FROM reviews WHERE product_id = 1'),
    (4, $$SELECT id, title FROM products WHERE category_id = 4 AND attributes @> '{"color": "black"}'$$);
~~~

![Таблица проверки результата SQL](screenshots/sql-04.png)

Запросы Q1–Q4, записанные во временную таблицу для сравнения планов.

**Что происходит.** Тексты четырёх запросов хранятся во временной таблице. Сначала удаляются индексы ЛР6, затем `ANALYZE` собирает статистику. `psql` берёт четыре строки из временной таблицы, добавляет к запросам `EXPLAIN (ANALYZE, BUFFERS)` и выполняет их через `\gexec`. Этот набор запускается дважды: до создания индексов и после. JIT отключён в обоих замерах.

**Результат.** В каждом плане проверяются фактические строки, способ доступа, обращения к буферам и `Execution Time`. Число найденных строк сохраняется.

### 4. Выбор индексов и чтение плана

**Требование.** Подобрать индексы по использованным фильтрам и объяснить, какую работу они выполняют.

~~~sql
CREATE INDEX idx_products_category_price ON products (category_id, price);
CREATE INDEX idx_products_attributes_gin ON products USING gin (attributes);
CREATE INDEX idx_order_items_product ON order_items (product_id);
CREATE INDEX idx_reviews_product ON reviews (product_id);
CREATE INDEX idx_orders_status_created ON orders (status, created_at);
~~~

![Таблица проверки результата SQL](screenshots/sql-05.png)

Каталог PostgreSQL после создания пяти индексов.

**Что происходит.** Составной B-tree ставит первым `category_id`, чтобы искать по равенству категории и диапазону цены. Индексы по `product_id` обслуживают поиск позиций и отзывов. GIN поддерживает предикат вложенности `@>` для JSONB. При фильтрации и по категории, и по цвету план может пересечь два набора указателей оператором `BitmapAnd`. Индекс `(status, created_at)` добавлен для отчётов по статусу и периоду, его нет в четырёх замерах чтения.

**Результат.** При контрольном прогоне Q1 и Q3 использовали `Index Scan`, Q2 — `Bitmap Heap Scan`, Q4 — `Bitmap Heap Scan` с `BitmapAnd`. Например, в Q2 индекс сразу находит позиции нужного товара, поэтому PostgreSQL обращается к меньшему числу буферов.

### 5. Стоимость записи и размер индексов

**Требование.** Оценить затраты на сопровождение индексов при одинаковой массовой вставке.

~~~sql
CREATE TEMP TABLE insert_benchmark (
    category_id integer, price numeric(12,2), attributes jsonb
);

EXPLAIN (ANALYZE, BUFFERS)
INSERT INTO insert_benchmark
SELECT g % 10 + 1, 100 + g % 10000, jsonb_build_object('color', g % 6, 'code', g)
FROM generate_series(1, 50000) AS g;

TRUNCATE insert_benchmark;
CREATE INDEX ON insert_benchmark (category_id, price);
CREATE INDEX ON insert_benchmark (price);
CREATE INDEX ON insert_benchmark USING gin (attributes);

~~~

![Таблица проверки результата SQL](screenshots/plans.png)

План вставки 50 000 строк без индексов. `Execution Time` показывает время первого замера.

После добавления индексов выполняется тот же запрос.

~~~sql
EXPLAIN (ANALYZE, BUFFERS)
INSERT INTO insert_benchmark
SELECT g % 10 + 1, 100 + g % 10000, jsonb_build_object('color', g % 6, 'code', g)
FROM generate_series(1, 50000) AS g;
~~~

![Таблица проверки результата SQL](screenshots/sql-07.png)

План второй вставки в ту же временную таблицу после её очистки и создания трёх индексов.

**Что происходит.** Первый замер выполняет вставку 50 000 строк в пустую временную таблицу. Затем `TRUNCATE` возвращает её к нулевому объёму, устанавливаются два B-tree и один GIN, и повторяется тот же `INSERT`. Размер индексов рабочего каталога отдельно измеряется через `pg_relation_size`.

**Результат.** В этом прогоне вставка заняла 60,629 мс без индексов и 298,461 мс с индексами. Время выросло примерно в 4,9 раза.

## Результаты

Получено 1200 непустых JSONB-документов. Ключ `author` есть у 240 товаров, чёрный цвет задан у 79.

Результаты того же прогона PostgreSQL 18.6, что и на снимках. До создания индексов все четыре запроса использовали `Seq Scan`.

| Запрос | Строк | План после индексации | До, мс | После, мс | Буферов до → после |
| --- | ---: | --- | ---: | ---: | ---: |
| Q1. Категория и диапазон цен | 11 | Index Scan по B-tree | 0,210 | 0,077 | 104 → 15 |
| Q2. Позиции заказа по товару | 2 | Bitmap Heap Scan по B-tree | 0,116 | 0,056 | 23 → 4 |
| Q3. Отзывы по товару | 1 | Index Scan по B-tree | 0,032 | 0,032 | 6 → 3 |
| Q4. Категория и чёрный цвет в JSONB | 8 | Bitmap Heap Scan с BitmapAnd по B-tree и GIN | 0,298 | 0,110 | 104 → 14 |

В таблице учтены обращения к буферам при выполнении запроса, включая `shared hit` и `shared read`. Размер GIN составил 80 кБ. Составной B-tree по категории и цене занял 64 кБ, как показано в таблице размеров индексов.

На этом наборе индексы уменьшили число обращений к буферам во всех четырёх запросах. Для Q3 время осталось тем же с точностью вывода: запрос находит всего один отзыв. В эксперименте со вставкой PostgreSQL дополнительно обновлял три индекса, поэтому запись заняла больше времени. При другом объёме данных и состоянии кеша замеры могут отличаться.

## Файлы

- [lab06.sql](lab06.sql)
