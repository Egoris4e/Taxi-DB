-- АИС «Междугородние перевозки маршрутным такси» — схема из 16 таблиц
-- PostgreSQL 11+. Повторный запуск пересоздаёт все объекты и сбрасывает данные.
--
-- Тестовые пользователи:
--   admin@taxi.local      / admin123       (администратор)
--   client@taxi.local     / client123      (пассажир)

DROP TABLE IF EXISTS
    passengers,
    trips,
    addresses,
    streets,
    street_types,
    settlements,
    settlement_types,
    cars,
    models,
    brands,
    drivers,
    phones,
    phone_types,
    routes,
    booking_statuses,
    users
CASCADE;

DROP PROCEDURE IF EXISTS register_passengers(INT, INT, INT, INT, INT, BOOLEAN);
DROP PROCEDURE IF EXISTS register_passengers(INT, INT, TEXT, INT, TEXT, BOOLEAN);
DROP PROCEDURE IF EXISTS set_booking_status(INT, INT);
DROP PROCEDURE IF EXISTS set_booking_status(INT, INT, BOOLEAN);
DROP FUNCTION IF EXISTS create_trip(INT, TEXT, INT, TIMESTAMP, DOUBLE PRECISION);
DROP FUNCTION IF EXISTS create_trip(INT, TEXT, INT, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_trips_by_period(TIMESTAMP, TIMESTAMP, INT, INT, DOUBLE PRECISION, DOUBLE PRECISION);
DROP FUNCTION IF EXISTS fn_trips_by_period(TIMESTAMP, TIMESTAMP, INT, INT, NUMERIC, NUMERIC);
DROP FUNCTION IF EXISTS fn_trip_passengers(INT);
DROP FUNCTION IF EXISTS fn_user_bookings(INT);
DROP FUNCTION IF EXISTS fn_pending_requests();
DROP FUNCTION IF EXISTS fn_car_load(TIMESTAMP, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_driver_load(TIMESTAMP, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_route_demand(TIMESTAMP, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_driver_availability(INT, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_car_availability(INT, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_driver_busy(INT, INT, TIMESTAMP, INT);
DROP FUNCTION IF EXISTS fn_car_busy(TEXT, INT, TIMESTAMP, INT);
DROP FUNCTION IF EXISTS route_gap(INT, INT);
DROP FUNCTION IF EXISTS fn_occupied(INT, INT);
DROP FUNCTION IF EXISTS trg_passenger_capacity() CASCADE;
DROP FUNCTION IF EXISTS trg_passenger_recount() CASCADE;
DROP FUNCTION IF EXISTS trg_trip_guard() CASCADE;
DROP FUNCTION IF EXISTS trg_trip_schedule() CASCADE;
DROP FUNCTION IF EXISTS trg_trip_protect_delete() CASCADE;

-- ---------------------------------------------------------------
-- 1. Таблицы (16 таблиц в соответствии с даталогической схемой)
-- ---------------------------------------------------------------

-- 1.1 Справочники адресов
CREATE TABLE settlement_types (
    id         SERIAL PRIMARY KEY,
    name       CHARACTER VARYING(64) NOT NULL UNIQUE,
    short_name CHARACTER VARYING(16)
);

CREATE TABLE settlements (
    id                 SERIAL PRIMARY KEY,
    name               CHARACTER VARYING(128) NOT NULL,
    short_name         CHARACTER VARYING(32),
    settlement_type_id INTEGER NOT NULL REFERENCES settlement_types(id) ON DELETE RESTRICT,
    UNIQUE (name, settlement_type_id)
);

CREATE TABLE street_types (
    id         SERIAL PRIMARY KEY,
    name       CHARACTER VARYING(64) NOT NULL UNIQUE,
    short_name CHARACTER VARYING(16)
);

CREATE TABLE streets (
    id             SERIAL PRIMARY KEY,
    name           CHARACTER VARYING(128) NOT NULL,
    short_name     CHARACTER VARYING(32),
    street_type_id INTEGER NOT NULL REFERENCES street_types(id) ON DELETE RESTRICT,
    UNIQUE (name, street_type_id)
);

CREATE TABLE addresses (
    id            SERIAL PRIMARY KEY,
    house         CHARACTER VARYING(16) NOT NULL,
    apartment     CHARACTER VARYING(16),
    short_name    CHARACTER VARYING(64),
    settlement_id INTEGER NOT NULL REFERENCES settlements(id) ON DELETE RESTRICT,
    street_id     INTEGER NOT NULL REFERENCES streets(id) ON DELETE RESTRICT
);

-- 1.2 Справочники транспорта
CREATE TABLE brands (
    id         SERIAL PRIMARY KEY,
    name       CHARACTER VARYING(64) NOT NULL UNIQUE,
    short_name CHARACTER VARYING(16)
);

CREATE TABLE models (
    id         SERIAL PRIMARY KEY,
    name       CHARACTER VARYING(64) NOT NULL,
    short_name CHARACTER VARYING(16),
    brand_id   INTEGER NOT NULL REFERENCES brands(id) ON DELETE RESTRICT,
    UNIQUE (name, brand_id)
);

CREATE TABLE cars (
    plate    CHARACTER VARYING(16) PRIMARY KEY,
    seats    INTEGER NOT NULL CHECK (seats BETWEEN 1 AND 30),
    brand_id INTEGER NOT NULL REFERENCES brands(id) ON DELETE RESTRICT,
    model_id INTEGER NOT NULL REFERENCES models(id) ON DELETE RESTRICT
);

-- 1.3 Справочники телефонов и водителей
CREATE TABLE phone_types (
    id         SERIAL PRIMARY KEY,
    name       CHARACTER VARYING(64) NOT NULL UNIQUE,
    short_name CHARACTER VARYING(16)
);

CREATE TABLE phones (
    id            SERIAL PRIMARY KEY,
    phone_number  CHARACTER VARYING(20) NOT NULL
                  CHECK (phone_number ~ '^\+7 \(9[0-9]{2}\) [0-9]{3}-[0-9]{2}-[0-9]{2}$'),
    phone_type_id INTEGER NOT NULL REFERENCES phone_types(id) ON DELETE RESTRICT
);

CREATE TABLE drivers (
    id          SERIAL PRIMARY KEY,
    last_name   CHARACTER VARYING(64) NOT NULL,
    first_name  CHARACTER VARYING(64) NOT NULL,
    middle_name CHARACTER VARYING(64),
    phone_id    INTEGER REFERENCES phones(id) ON DELETE SET NULL
);

-- 1.4 Маршруты, статусы бронирования и пользователи
CREATE TABLE routes (
    id         SERIAL PRIMARY KEY,
    name       CHARACTER VARYING(128) NOT NULL UNIQUE,
    short_name CHARACTER VARYING(32)
);

CREATE TABLE booking_statuses (
    id            SERIAL PRIMARY KEY,
    name          CHARACTER VARYING(64) NOT NULL UNIQUE,
    occupies_seat BOOLEAN NOT NULL,
    short_name    CHARACTER VARYING(16)
);

CREATE TABLE users (
    id            SERIAL PRIMARY KEY,
    is_admin      BOOLEAN NOT NULL DEFAULT FALSE,
    role          CHARACTER VARYING(16) NOT NULL DEFAULT 'passenger'
                  CHECK (role IN ('passenger', 'dispatcher', 'admin')),
    email         CHARACTER VARYING(120) NOT NULL UNIQUE CHECK (email LIKE '%_@_%'),
    password_hash CHARACTER VARYING(256) NOT NULL
);

-- 1.5 Транзакционное ядро
CREATE TABLE trips (
    id               SERIAL PRIMARY KEY,
    departure_time   TIMESTAMP NOT NULL,
    price            DOUBLE PRECISION NOT NULL DEFAULT 0 CHECK (price >= 0),
    passengers_count INTEGER NOT NULL DEFAULT 0 CHECK (passengers_count >= 0),
    route_id         INTEGER NOT NULL REFERENCES routes(id) ON DELETE RESTRICT,
    car_plate        CHARACTER VARYING(16) NOT NULL REFERENCES cars(plate)
                         ON UPDATE CASCADE ON DELETE RESTRICT,
    driver_id        INTEGER NOT NULL REFERENCES drivers(id) ON DELETE RESTRICT,
    UNIQUE (car_plate, departure_time),
    UNIQUE (driver_id, departure_time)
);

CREATE TABLE passengers (
    id         SERIAL PRIMARY KEY,
    pax_count  INTEGER NOT NULL CHECK (pax_count BETWEEN 1 AND 30),
    created_at TIMESTAMP NOT NULL DEFAULT now(),
    trip_id    INTEGER NOT NULL REFERENCES trips(id) ON DELETE CASCADE,
    status_id  INTEGER NOT NULL DEFAULT 1 REFERENCES booking_statuses(id) ON DELETE RESTRICT,
    address_id INTEGER NOT NULL REFERENCES addresses(id) ON DELETE RESTRICT,
    user_id    INTEGER REFERENCES users(id) ON DELETE SET NULL,
    phone_id   INTEGER REFERENCES phones(id) ON DELETE SET NULL
);

CREATE INDEX idx_passengers_trip ON passengers(trip_id);
CREATE INDEX idx_passengers_user ON passengers(user_id);
CREATE INDEX idx_trips_departure ON trips(departure_time);

-- Статусы бронирования (неподтверждённая и отменённая брони места не занимают)
INSERT INTO booking_statuses(id, name, occupies_seat, short_name) VALUES
    (1, 'Ожидает подтверждения', FALSE, 'Ожид.'),
    (2, 'Подтверждена',          TRUE,  'Подтв.'),
    (3, 'Отменена',              FALSE, 'Отм.');
SELECT setval('booking_statuses_id_seq', 3);

-- ---------------------------------------------------------------
-- 2. Вспомогательные функции
-- ---------------------------------------------------------------

-- Число занятых мест на рейсе (учитываются только подтверждённые брони)
CREATE FUNCTION fn_occupied(p_trip_id INT, p_exclude INT DEFAULT NULL)
RETURNS INT LANGUAGE sql AS $$
    SELECT COALESCE(SUM(p.pax_count), 0)::INT
    FROM passengers p
    JOIN booking_statuses s ON s.id = p.status_id
    WHERE p.trip_id = p_trip_id
      AND s.occupies_seat
      AND p.id IS DISTINCT FROM p_exclude;
$$;

-- Минимальный интервал между рейсами водителя/машины:
-- обратное направление (формат 'Пункт А — Пункт Б') – 12 часов, любое другое – 24 часа
CREATE FUNCTION route_gap(p_a INT, p_b INT) RETURNS INTERVAL LANGUAGE sql AS $$
    SELECT CASE WHEN EXISTS (
        SELECT 1
        FROM routes x
        JOIN routes y
          ON TRIM(split_part(x.name, '—', 1)) = TRIM(split_part(y.name, '—', 2))
         AND TRIM(split_part(x.name, '—', 2)) = TRIM(split_part(y.name, '—', 1))
        WHERE x.id = p_a AND y.id = p_b
    )
    THEN INTERVAL '12 hours' ELSE INTERVAL '24 hours' END;
$$;

-- Занят ли водитель для нового рейса
CREATE FUNCTION fn_driver_busy(p_driver_id INT, p_route_id INT, p_departure TIMESTAMP,
                               p_exclude INT DEFAULT NULL)
RETURNS BOOLEAN LANGUAGE sql AS $$
    SELECT EXISTS (
        SELECT 1 FROM trips t
        WHERE t.driver_id = p_driver_id
          AND t.id IS DISTINCT FROM p_exclude
          AND t.departure_time > p_departure - route_gap(t.route_id, p_route_id)
          AND t.departure_time < p_departure + route_gap(t.route_id, p_route_id));
$$;

-- Занята ли машина для нового рейса
CREATE FUNCTION fn_car_busy(p_car_plate TEXT, p_route_id INT, p_departure TIMESTAMP,
                            p_exclude INT DEFAULT NULL)
RETURNS BOOLEAN LANGUAGE sql AS $$
    SELECT EXISTS (
        SELECT 1 FROM trips t
        WHERE t.car_plate = p_car_plate
          AND t.id IS DISTINCT FROM p_exclude
          AND t.departure_time > p_departure - route_gap(t.route_id, p_route_id)
          AND t.departure_time < p_departure + route_gap(t.route_id, p_route_id));
$$;

-- ---------------------------------------------------------------
-- 3. Триггеры
-- ---------------------------------------------------------------

-- 3.1 Контроль вместимости машины и запрет брони на уже ушедший рейс
CREATE FUNCTION trg_passenger_capacity() RETURNS trigger AS $$
DECLARE
    v_seats     INT;
    v_departure TIMESTAMP;
    v_occupies  BOOLEAN;
BEGIN
    SELECT c.seats, t.departure_time INTO v_seats, v_departure
    FROM trips t JOIN cars c ON c.plate = t.car_plate
    WHERE t.id = NEW.trip_id;

    IF TG_OP = 'INSERT' AND v_departure <= now() THEN
        RAISE EXCEPTION 'Рейс уже отправился, регистрация пассажиров невозможна';
    END IF;

    SELECT occupies_seat INTO v_occupies FROM booking_statuses WHERE id = NEW.status_id;
    IF NOT v_occupies THEN
        RETURN NEW;
    END IF;

    IF fn_occupied(NEW.trip_id, NEW.id) + NEW.pax_count > v_seats THEN
        RAISE EXCEPTION 'Недостаточно мест: в машине % мест, занято %, добавляется %',
            v_seats, fn_occupied(NEW.trip_id, NEW.id), NEW.pax_count;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER passenger_capacity
BEFORE INSERT OR UPDATE ON passengers
FOR EACH ROW EXECUTE FUNCTION trg_passenger_capacity();

-- 3.2 Автоматический пересчёт trips.passengers_count
CREATE FUNCTION trg_passenger_recount() RETURNS trigger AS $$
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        UPDATE trips SET passengers_count = fn_occupied(OLD.trip_id) WHERE id = OLD.trip_id;
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        UPDATE trips SET passengers_count = fn_occupied(NEW.trip_id) WHERE id = NEW.trip_id;
    END IF;
    RETURN NULL;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER passenger_recount
AFTER INSERT OR UPDATE OR DELETE ON passengers
FOR EACH ROW EXECUTE FUNCTION trg_passenger_recount();

-- 3.3 Защита рейса: счётчик пассажиров не задаётся вручную, проверка вместимости при смене машины
CREATE FUNCTION trg_trip_guard() RETURNS trigger AS $$
DECLARE
    v_seats INT;
    v_used  INT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.passengers_count := 0;
    ELSE
        IF NEW.route_id <> OLD.route_id THEN
            RAISE EXCEPTION 'Направление рейса изменить нельзя';
        END IF;
        v_used := fn_occupied(NEW.id);
        NEW.passengers_count := v_used;
        SELECT seats INTO v_seats FROM cars WHERE plate = NEW.car_plate;
        IF v_used > v_seats THEN
            RAISE EXCEPTION 'В выбранной машине % мест, а на рейсе уже % пассажиров',
                v_seats, v_used;
        END IF;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trip_guard
BEFORE INSERT OR UPDATE ON trips
FOR EACH ROW EXECUTE FUNCTION trg_trip_guard();

-- 3.4 Расписание: рейс в будущем; интервал между рейсами водителя и машины
CREATE FUNCTION trg_trip_schedule() RETURNS trigger AS $$
BEGIN
    IF TG_OP = 'INSERT' AND NEW.departure_time <= now() THEN
        RAISE EXCEPTION 'Время отправления должно быть в будущем';
    END IF;
    IF fn_driver_busy(NEW.driver_id, NEW.route_id, NEW.departure_time, NEW.id) THEN
        RAISE EXCEPTION 'Водитель занят';
    END IF;
    IF fn_car_busy(NEW.car_plate, NEW.route_id, NEW.departure_time, NEW.id) THEN
        RAISE EXCEPTION 'Машина занята';
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trip_schedule
BEFORE INSERT OR UPDATE OF route_id, car_plate, driver_id, departure_time ON trips
FOR EACH ROW EXECUTE FUNCTION trg_trip_schedule();

-- 3.5 Рейс с зарегистрированными пассажирами удалить нельзя
CREATE FUNCTION trg_trip_protect_delete() RETURNS trigger AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM passengers WHERE trip_id = OLD.id AND status_id <> 3) THEN
        RAISE EXCEPTION 'Нельзя удалить рейс: на него уже зарегистрированы пассажиры';
    END IF;
    RETURN OLD;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trip_protect_delete
BEFORE DELETE ON trips
FOR EACH ROW EXECUTE FUNCTION trg_trip_protect_delete();

-- ---------------------------------------------------------------
-- 4. Хранимые процедуры и функции
-- ---------------------------------------------------------------

-- Создание рейса, возвращает его id
CREATE FUNCTION create_trip(p_route_id INT, p_car_plate TEXT, p_driver_id INT,
                            p_departure TIMESTAMP, p_price DOUBLE PRECISION)
RETURNS INT AS $$
DECLARE
    v_id INT;
BEGIN
    INSERT INTO trips(route_id, car_plate, driver_id, departure_time, price)
    VALUES (p_route_id, p_car_plate, p_driver_id, p_departure, p_price)
    RETURNING id INTO v_id;
    RETURN v_id;
END $$ LANGUAGE plpgsql;

-- Регистрация пассажиров. Если такая заявка уже есть, количество суммируется.
-- p_confirm = TRUE (оформляет персонал): бронь сразу «Подтверждена».
CREATE PROCEDURE register_passengers(p_trip_id INT, p_user_id INT, p_address_id INT,
                                     p_count INT, p_phone_id INT, p_confirm BOOLEAN DEFAULT FALSE)
LANGUAGE plpgsql AS $$
DECLARE
    v_status INT := CASE WHEN p_confirm THEN 2 ELSE 1 END;
BEGIN
    IF p_count IS NULL OR p_count <= 0 THEN
        RAISE EXCEPTION 'Количество пассажиров должно быть положительным';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM trips WHERE id = p_trip_id) THEN
        RAISE EXCEPTION 'Рейс не найден';
    END IF;

    UPDATE passengers
    SET pax_count = pax_count + p_count,
        phone_id  = COALESCE(p_phone_id, phone_id)
    WHERE trip_id    = p_trip_id
      AND address_id = p_address_id
      AND user_id    IS NOT DISTINCT FROM p_user_id
      AND status_id  = v_status;

    IF NOT FOUND THEN
        INSERT INTO passengers(trip_id, user_id, status_id, address_id, pax_count, phone_id)
        VALUES (p_trip_id, p_user_id, v_status, p_address_id, p_count, p_phone_id);
    END IF;
END $$;

-- Смена статуса бронирования
CREATE PROCEDURE set_booking_status(p_passenger_id INT, p_status_id INT)
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM booking_statuses WHERE id = p_status_id) THEN
        RAISE EXCEPTION 'Статус бронирования не найден';
    END IF;
    UPDATE passengers
    SET status_id = p_status_id
    WHERE id = p_passenger_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Бронирование не найдено';
    END IF;
END $$;

-- Рейсы с фильтрами (NULL = без ограничения)
CREATE FUNCTION fn_trips_by_period(p_from TIMESTAMP, p_to TIMESTAMP,
                                   p_route_id INT DEFAULT NULL, p_min_free INT DEFAULT NULL,
                                   p_min_price DOUBLE PRECISION DEFAULT NULL,
                                   p_max_price DOUBLE PRECISION DEFAULT NULL)
RETURNS TABLE(trip_id INT, route_name TEXT, departure_time TIMESTAMP, car_plate TEXT, car_name TEXT,
              driver TEXT, passengers INT, seats INT, free_seats INT, price DOUBLE PRECISION,
              has_bookings BOOLEAN)
LANGUAGE sql AS $$
    SELECT t.id, r.name::TEXT, t.departure_time,
           t.car_plate::TEXT, (b.name || ' ' || m.name)::TEXT,
           (d.last_name || ' ' || d.first_name || COALESCE(' ' || d.middle_name, ''))::TEXT,
           t.passengers_count, c.seats, c.seats - t.passengers_count, t.price,
           EXISTS (SELECT 1 FROM passengers p WHERE p.trip_id = t.id AND p.status_id <> 3)
    FROM trips t
    JOIN routes  r ON r.id    = t.route_id
    JOIN cars    c ON c.plate = t.car_plate
    JOIN brands  b ON b.id    = c.brand_id
    JOIN models  m ON m.id    = c.model_id
    JOIN drivers d ON d.id    = t.driver_id
    WHERE (p_from      IS NULL OR t.departure_time >= p_from)
      AND (p_to        IS NULL OR t.departure_time <  p_to)
      AND (p_route_id  IS NULL OR t.route_id = p_route_id)
      AND (p_min_free  IS NULL OR c.seats - t.passengers_count >= p_min_free)
      AND (p_min_price IS NULL OR t.price >= p_min_price)
      AND (p_max_price IS NULL OR t.price <= p_max_price)
    ORDER BY t.departure_time;
$$;

-- Водители и их доступность для нового рейса
CREATE FUNCTION fn_driver_availability(p_route_id INT, p_departure TIMESTAMP)
RETURNS TABLE(driver_id INT, full_name TEXT, is_free BOOLEAN)
LANGUAGE sql AS $$
    SELECT d.id,
           (d.last_name || ' ' || d.first_name || COALESCE(' ' || d.middle_name, ''))::TEXT,
           NOT fn_driver_busy(d.id, p_route_id, p_departure)
    FROM drivers d
    ORDER BY d.last_name, d.first_name;
$$;

-- Машины и их доступность для нового рейса
CREATE FUNCTION fn_car_availability(p_route_id INT, p_departure TIMESTAMP)
RETURNS TABLE(car_plate TEXT, car TEXT, seats INT, is_free BOOLEAN)
LANGUAGE sql AS $$
    SELECT c.plate::TEXT, (b.name || ' ' || m.name)::TEXT, c.seats,
           NOT fn_car_busy(c.plate, p_route_id, p_departure)
    FROM cars c
    JOIN brands b ON b.id = c.brand_id
    JOIN models m ON m.id = c.model_id
    ORDER BY c.plate;
$$;

-- Бронирования выбранного рейса
CREATE FUNCTION fn_trip_passengers(p_trip_id INT)
RETURNS TABLE(passenger_id INT, address TEXT, pax_count INT, phone TEXT,
              status_id INT, status TEXT, client TEXT)
LANGUAGE sql AS $$
    SELECT p.id,
           (st.short_name || ' ' || sl.name || ', ' || strt.short_name || ' ' || str.name ||
            ', д. ' || a.house || COALESCE(', кв. ' || a.apartment, ''))::TEXT,
           p.pax_count,
           ph.phone_number::TEXT,
           p.status_id,
           s.name::TEXT,
           COALESCE(u.email, 'диспетчер')::TEXT
    FROM passengers p
    JOIN booking_statuses s ON s.id = p.status_id
    JOIN addresses a        ON a.id = p.address_id
    JOIN settlements sl     ON sl.id = a.settlement_id
    JOIN settlement_types st ON st.id = sl.settlement_type_id
    JOIN streets str        ON str.id = a.street_id
    JOIN street_types strt  ON strt.id = str.street_type_id
    LEFT JOIN phones ph     ON ph.id = p.phone_id
    LEFT JOIN users u       ON u.id  = p.user_id
    WHERE p.trip_id = p_trip_id
    ORDER BY p.created_at, p.id;
$$;

-- Бронирования конкретного пользователя
CREATE FUNCTION fn_user_bookings(p_user_id INT)
RETURNS TABLE(passenger_id INT, trip_id INT, route_name TEXT, departure_time TIMESTAMP,
              address TEXT, pax_count INT, status_id INT, status TEXT,
              price DOUBLE PRECISION, total DOUBLE PRECISION)
LANGUAGE sql AS $$
    SELECT p.id, t.id, r.name::TEXT, t.departure_time,
           (st.short_name || ' ' || sl.name || ', ' || strt.short_name || ' ' || str.name ||
            ', д. ' || a.house || COALESCE(', кв. ' || a.apartment, ''))::TEXT,
           p.pax_count, p.status_id, s.name::TEXT,
           t.price, t.price * p.pax_count
    FROM passengers p
    JOIN trips t             ON t.id = p.trip_id
    JOIN routes r            ON r.id = t.route_id
    JOIN booking_statuses s  ON s.id = p.status_id
    JOIN addresses a         ON a.id = p.address_id
    JOIN settlements sl      ON sl.id = a.settlement_id
    JOIN settlement_types st ON st.id = sl.settlement_type_id
    JOIN streets str         ON str.id = a.street_id
    JOIN street_types strt   ON strt.id = str.street_type_id
    WHERE p.user_id = p_user_id
    ORDER BY t.departure_time DESC, p.id;
$$;

-- Новые заявки пассажиров, ожидающие подтверждения
CREATE FUNCTION fn_pending_requests()
RETURNS TABLE(passenger_id INT, trip_id INT, route_name TEXT, departure_time TIMESTAMP,
              address TEXT, pax_count INT, phone TEXT, client TEXT)
LANGUAGE sql AS $$
    SELECT p.id, t.id, r.name::TEXT, t.departure_time,
           (st.short_name || ' ' || sl.name || ', ' || strt.short_name || ' ' || str.name ||
            ', д. ' || a.house || COALESCE(', кв. ' || a.apartment, ''))::TEXT,
           p.pax_count, ph.phone_number::TEXT, u.email::TEXT
    FROM passengers p
    JOIN trips t             ON t.id = p.trip_id
    JOIN routes r            ON r.id = t.route_id
    JOIN addresses a         ON a.id = p.address_id
    JOIN settlements sl      ON sl.id = a.settlement_id
    JOIN settlement_types st ON st.id = sl.settlement_type_id
    JOIN streets str         ON str.id = a.street_id
    JOIN street_types strt   ON strt.id = str.street_type_id
    LEFT JOIN phones ph      ON ph.id = p.phone_id
    JOIN users u             ON u.id = p.user_id
    WHERE p.status_id = 1 AND t.departure_time > now()
    ORDER BY p.created_at;
$$;

-- Загруженность водителей за период
CREATE FUNCTION fn_driver_load(p_from TIMESTAMP, p_to TIMESTAMP)
RETURNS TABLE(driver TEXT, trips BIGINT, passengers BIGINT)
LANGUAGE sql AS $$
    SELECT (d.last_name || ' ' || d.first_name || COALESCE(' ' || d.middle_name, ''))::TEXT,
           COUNT(t.id),
           COALESCE(SUM(t.passengers_count), 0)::BIGINT
    FROM drivers d
    LEFT JOIN trips t ON t.driver_id = d.id
         AND (p_from IS NULL OR t.departure_time >= p_from)
         AND (p_to   IS NULL OR t.departure_time <  p_to)
    GROUP BY d.id, d.last_name, d.first_name, d.middle_name
    ORDER BY 2 DESC, 1;
$$;

-- Загруженность машин за период
CREATE FUNCTION fn_car_load(p_from TIMESTAMP, p_to TIMESTAMP)
RETURNS TABLE(car_plate TEXT, car TEXT, trips BIGINT, passengers BIGINT)
LANGUAGE sql AS $$
    SELECT c.plate::TEXT, (b.name || ' ' || m.name)::TEXT, COUNT(t.id),
           COALESCE(SUM(t.passengers_count), 0)::BIGINT
    FROM cars c
    JOIN brands b ON b.id = c.brand_id
    JOIN models m ON m.id = c.model_id
    LEFT JOIN trips t ON t.car_plate = c.plate
         AND (p_from IS NULL OR t.departure_time >= p_from)
         AND (p_to   IS NULL OR t.departure_time <  p_to)
    GROUP BY c.plate, b.name, m.name
    ORDER BY 3 DESC, 1;
$$;

-- Востребованность направлений за период
CREATE FUNCTION fn_route_demand(p_from TIMESTAMP, p_to TIMESTAMP)
RETURNS TABLE(route_name TEXT, trips BIGINT, passengers BIGINT, avg_passengers NUMERIC)
LANGUAGE sql AS $$
    SELECT r.name::TEXT, COUNT(t.id),
           COALESCE(SUM(t.passengers_count), 0)::BIGINT,
           COALESCE(ROUND(AVG(t.passengers_count), 1), 0)
    FROM routes r
    LEFT JOIN trips t ON t.route_id = r.id
         AND (p_from IS NULL OR t.departure_time >= p_from)
         AND (p_to   IS NULL OR t.departure_time <  p_to)
    GROUP BY r.id, r.name
    ORDER BY 2 DESC, 1;
$$;

-- ---------------------------------------------------------------
-- 5. Тестовые данные
-- ---------------------------------------------------------------

INSERT INTO settlement_types(name, short_name) VALUES
    ('город', 'г.');

INSERT INTO settlements(name, short_name, settlement_type_id) VALUES
    ('Оренбург',     'Оренбург',     1), -- 1
    ('Орск',         'Орск',         1), -- 2
    ('Бузулук',      'Бузулук',      1), -- 3
    ('Екатеринбург', 'Екатеринбург', 1), -- 4
    ('Уфа',          'Уфа',          1); -- 5

INSERT INTO street_types(name, short_name) VALUES
    ('улица', 'ул.');

INSERT INTO streets(name, short_name, street_type_id) VALUES
    ('Победы',          'Победы',          1), -- 1
    ('Дзержинского',    'Дзержинского',    1), -- 2
    ('Родимцева',       'Родимцева',       1), -- 3
    ('Терешковой',      'Терешковой',      1), -- 4
    ('Чкалова',         'Чкалова',         1), -- 5
    ('Гагарина',        'Гагарина',        1), -- 6
    ('Тополиная',       'Тополиная',       1), -- 7
    ('Салмышская',      'Салмышская',      1), -- 8
    ('Ленина',          'Ленина',          1), -- 9
    ('Станиславского',  'Станиславского',  1), -- 10
    ('Новая',           'Новая',           1), -- 11
    ('Володарского',    'Володарского',    1), -- 12
    ('Чапаева',         'Чапаева',         1), -- 13
    ('Первомайская',    'Первомайская',    1), -- 14
    ('Персиянова',      'Персиянова',      1), -- 15
    ('Малышева',        'Малышева',        1), -- 16
    ('Московская',      'Московская',      1), -- 17
    ('Октября',         'Октября',         1); -- 18

INSERT INTO addresses(house, apartment, short_name, settlement_id, street_id) VALUES
    ('12', NULL, 'Оренбург, Победы 12',         1, 1),  -- 1
    ('8',  NULL, 'Оренбург, Дзержинского 8',    1, 2),  -- 2
    ('5',  NULL, 'Оренбург, Родимцева 5',       1, 3),  -- 3
    ('20', NULL, 'Оренбург, Терешковой 20',     1, 4),  -- 4
    ('33', NULL, 'Оренбург, Чкалова 33',        1, 5),  -- 5
    ('45', NULL, 'Оренбург, Гагарина 45',       1, 6),  -- 6
    ('4',  NULL, 'Оренбург, Тополиная 4',       1, 7),  -- 7
    ('54', NULL, 'Оренбург, Салмышская 54',     1, 8),  -- 8
    ('42', NULL, 'Орск, Ленина 42',             2, 9),  -- 9
    ('15', NULL, 'Орск, Станиславского 15',     2, 10), -- 10
    ('14', NULL, 'Оренбург, Новая 14',          1, 11), -- 11
    ('18', NULL, 'Оренбург, Володарского 18',   1, 12), -- 12
    ('7',  NULL, 'Бузулук, Чапаева 7',          3, 13), -- 13
    ('12', NULL, 'Бузулук, Первомайская 12',    3, 14), -- 14
    ('10', NULL, 'Оренбург, Персиянова 10',     1, 15), -- 15
    ('51', NULL, 'Екатеринбург, Малышева 51',   4, 16), -- 16
    ('17', NULL, 'Оренбург, Московская 17',     1, 17), -- 17
    ('34', NULL, 'Уфа, Октября 34',             5, 18); -- 18

INSERT INTO phone_types(name, short_name) VALUES
    ('Мобильный', 'моб.'),
    ('Рабочий',   'раб.');

INSERT INTO phones(phone_number, phone_type_id) VALUES
    -- Водители (1..6)
    ('+7 (912) 000-11-22', 2), -- 1
    ('+7 (922) 333-44-55', 2), -- 2
    ('+7 (932) 666-77-88', 2), -- 3
    ('+7 (903) 412-89-10', 2), -- 4
    ('+7 (905) 741-25-36', 2), -- 5
    ('+7 (919) 852-96-41', 2), -- 6
    -- Пассажиры (7..20)
    ('+7 (900) 111-22-33', 1), -- 7
    ('+7 (900) 111-22-34', 1), -- 8
    ('+7 (900) 111-22-35', 1), -- 9
    ('+7 (900) 555-66-77', 1), -- 10
    ('+7 (900) 222-33-44', 1), -- 11
    ('+7 (900) 222-33-45', 1), -- 12
    ('+7 (901) 445-12-89', 1), -- 13
    ('+7 (902) 784-19-03', 1), -- 14
    ('+7 (900) 333-44-55', 1), -- 15
    ('+7 (903) 612-88-40', 1), -- 16
    ('+7 (904) 991-02-17', 1), -- 17
    ('+7 (900) 444-55-66', 1), -- 18
    ('+7 (900) 444-55-67', 1), -- 19
    ('+7 (905) 120-34-56', 1); -- 20

INSERT INTO brands(name, short_name) VALUES
    ('ГАЗ',        'ГАЗ'),       -- 1
    ('Ford',       'Ford'),      -- 2
    ('Mercedes',   'MB'),        -- 3
    ('Volkswagen', 'VW'),        -- 4
    ('Peugeot',    'Peugeot'),   -- 5
    ('Iveco',      'Iveco');     -- 6

INSERT INTO models(name, short_name, brand_id) VALUES
    ('Газель Next',     'Next',     1), -- 1
    ('Transit',         'Transit',  2), -- 2
    ('Sprinter',        'Sprinter', 3), -- 3
    ('Газель Business', 'Business', 1), -- 4
    ('Crafter',         'Crafter',  4), -- 5
    ('Boxer',           'Boxer',    5), -- 6
    ('Daily',           'Daily',    6); -- 7

INSERT INTO cars(plate, seats, brand_id, model_id) VALUES
    ('А123ВС56', 13, 1, 1),
    ('В456КМ56', 16, 2, 2),
    ('Е789НТ56', 18, 3, 3),
    ('К321ОР56',  8, 1, 4),
    ('М654ТУ56', 19, 4, 5),
    ('О987ХВ56', 15, 5, 6),
    ('Р147АЕ56', 20, 6, 7);

INSERT INTO drivers(last_name, first_name, middle_name, phone_id) VALUES
    ('Петров',   'Алексей', 'Иванович',      1), -- 1
    ('Сидоров',  'Дмитрий', 'Сергеевич',     2), -- 2
    ('Кузнецов', 'Игорь',   'Павлович',      3), -- 3
    ('Морозов',  'Сергей',  'Владимирович',  4), -- 4
    ('Волков',   'Андрей',  'Николаевич',    5), -- 5
    ('Новиков',  'Евгений', 'Александрович', 6); -- 6

INSERT INTO routes(name, short_name) VALUES
    ('Оренбург — Орск',         'ОРН—ОРС'), -- 1
    ('Орск — Оренбург',         'ОРС—ОРН'), -- 2
    ('Оренбург — Самара',       'ОРН—СМР'), -- 3
    ('Самара — Оренбург',       'СМР—ОРН'), -- 4
    ('Оренбург — Уфа',          'ОРН—УФА'), -- 5
    ('Уфа — Оренбург',          'УФА—ОРН'), -- 6
    ('Оренбург — Бузулук',      'ОРН—БЗЛ'), -- 7
    ('Бузулук — Оренбург',      'БЗЛ—ОРН'), -- 8
    ('Оренбург — Соль-Илецк',   'ОРН—СЛЦ'), -- 9
    ('Соль-Илецк — Оренбург',   'СЛЦ—ОРН'), -- 10
    ('Оренбург — Екатеринбург', 'ОРН—ЕКБ'), -- 11
    ('Екатеринбург — Оренбург', 'ЕКБ—ОРН'); -- 12

INSERT INTO users(is_admin, role, email, password_hash) VALUES
    (TRUE,  'admin',      'admin@taxi.local',
     'pbkdf2:sha256:600000$777fb2367b03d220$87585fff15edc9625fe1240f394888ece531bab7ea08eb546c0b0fd29b1a45c4'), -- 1
    (FALSE, 'dispatcher', 'dispatcher@taxi.local',
     'pbkdf2:sha256:600000$d98aa1117106d16c$6292c7224338564dd874c5b90537e68f299516551b42178ccc94a80d7e4bd9e8'), -- 2
    (FALSE, 'passenger',  'client@taxi.local',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b'), -- 3
    (FALSE, 'passenger',  'ivanova.elena@mail.ru',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b'), -- 4
    (FALSE, 'passenger',  'smirnov.pavel@yandex.ru',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b'), -- 5
    (FALSE, 'passenger',  'kozlova.anna@gmail.com',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b'), -- 6
    (FALSE, 'passenger',  'fedorov.maks@bk.ru',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b'); -- 7

-- Рейсы соблюдают правила расписания (12 ч для обратного направления, 24 ч для прочих)
INSERT INTO trips(route_id, car_plate, driver_id, departure_time, price) VALUES
    (1,  'А123ВС56', 1, date_trunc('day', now()) + interval '1 day 7 hours 30 minutes',  1000),
    (3,  'В456КМ56', 2, date_trunc('day', now()) + interval '1 day 9 hours',             2500),
    (5,  'Е789НТ56', 3, date_trunc('day', now()) + interval '2 days 6 hours 45 minutes', 2000),
    (2,  'А123ВС56', 1, date_trunc('day', now()) + interval '1 day 20 hours',            1000),
    (1,  'К321ОР56', 2, date_trunc('day', now()) + interval '3 days 12 hours',           1000),
    (7,  'М654ТУ56', 4, date_trunc('day', now()) + interval '1 day 10 hours 15 minutes', 1200),
    (8,  'М654ТУ56', 4, date_trunc('day', now()) + interval '1 day 22 hours 30 minutes', 1200),
    (9,  'О987ХВ56', 5, date_trunc('day', now()) + interval '1 day 11 hours',             450),
    (10, 'О987ХВ56', 5, date_trunc('day', now()) + interval '2 days 0 hours',             450),
    (11, 'Р147АЕ56', 6, date_trunc('day', now()) + interval '2 days 18 hours',           3800),
    (12, 'Р147АЕ56', 6, date_trunc('day', now()) + interval '3 days 8 hours',            3800),
    (4,  'В456КМ56', 2, date_trunc('day', now()) + interval '2 days 9 hours',            2500),
    (6,  'Е789НТ56', 3, date_trunc('day', now()) + interval '3 days 19 hours 30 minutes',2000);

CALL register_passengers(1, NULL, 1,  3, 7,  TRUE);
CALL register_passengers(1, NULL, 2,  2, 8,  TRUE);
CALL register_passengers(1, NULL, 3,  4, 9,  TRUE);
CALL register_passengers(1, 3,    4,  2, 10, TRUE);

CALL register_passengers(2, NULL, 1,  2, 11, TRUE);
CALL register_passengers(2, NULL, 4,  5, 12, TRUE);
CALL register_passengers(2, 4,    5,  6, 13, TRUE);
CALL register_passengers(2, 5,    6,  2, 14, TRUE);

CALL register_passengers(3, NULL, 7,  7, 15, TRUE);
CALL register_passengers(3, 6,    1,  4, 16, TRUE);
CALL register_passengers(3, 7,    8,  3, 17, TRUE);

CALL register_passengers(4, NULL, 9,  5, 18, TRUE);
CALL register_passengers(4, NULL, 10, 3, 19, TRUE);

CALL register_passengers(5, NULL, 11, 4, 20, TRUE);
CALL register_passengers(5, 3,    1,  2, 10, FALSE);

CALL register_passengers(6, 4,    5,  3, 13, TRUE);
CALL register_passengers(6, NULL, 12, 5, 11, TRUE);
CALL register_passengers(6, 5,    6,  4, 14, TRUE);

CALL register_passengers(7, NULL, 13, 6, 12, TRUE);
CALL register_passengers(7, 4,    14, 3, 13, TRUE);

CALL register_passengers(8, NULL, 4,  6, 15, TRUE);
CALL register_passengers(8, 6,    1,  4, 16, TRUE);
CALL register_passengers(8, 7,    8,  3, 17, FALSE);

CALL register_passengers(9, NULL, 15, 7, 18, TRUE);

CALL register_passengers(10, 5,   6,  3, 14, TRUE);
CALL register_passengers(10, NULL,3,  8, 19, TRUE);
CALL register_passengers(10, 3,   4,  2, 10, FALSE);

CALL register_passengers(11, NULL,16, 6, 20, TRUE);
CALL register_passengers(12, 6,   17, 4, 16, TRUE);
CALL register_passengers(13, 7,   18, 5, 17, TRUE);

CALL register_passengers(3, 3, 1, 1, 10, FALSE);

DO $$
DECLARE
    v_pid INT;
BEGIN
    SELECT MAX(id) INTO v_pid
    FROM passengers
    WHERE trip_id = 3 AND user_id = 3;

    IF v_pid IS NOT NULL THEN
        CALL set_booking_status(v_pid, 3);
    END IF;
END $$;
