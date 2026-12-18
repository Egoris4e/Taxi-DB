-- АИС «Междугородние перевозки маршрутным такси» — схема из 7 таблиц
-- PostgreSQL 11+. Повторный запуск пересоздаёт все объекты и сбрасывает данные.
--
-- Тестовые пользователи:
--   admin@taxi.local      / admin123       (администратор)
--   dispatcher@taxi.local / dispatcher123  (диспетчер)
--   client@taxi.local     / client123      (пассажир)

DROP TABLE IF EXISTS passenger, trip, booking_status, route, users, driver, car CASCADE;
DROP PROCEDURE IF EXISTS register_passengers(INT, TEXT, INT);
DROP PROCEDURE IF EXISTS register_passengers(INT, INT, TEXT, INT, TEXT, BOOLEAN);
DROP PROCEDURE IF EXISTS set_booking_status(INT, INT);
DROP PROCEDURE IF EXISTS set_booking_status(INT, INT, BOOLEAN);
DROP FUNCTION IF EXISTS create_trip(TEXT, INT, TEXT, TIMESTAMP);
DROP FUNCTION IF EXISTS create_trip(INT, TEXT, INT, TIMESTAMP);
DROP FUNCTION IF EXISTS create_trip(INT, TEXT, INT, TIMESTAMP, NUMERIC);
DROP FUNCTION IF EXISTS fn_trips_by_period(TIMESTAMP, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_trips_by_period(TIMESTAMP, TIMESTAMP, INT, INT, NUMERIC, NUMERIC);
DROP FUNCTION IF EXISTS fn_trip_passengers(INT);
DROP FUNCTION IF EXISTS fn_user_bookings(INT);
DROP FUNCTION IF EXISTS fn_user_notices(INT);
DROP FUNCTION IF EXISTS fn_pending_requests();
DROP FUNCTION IF EXISTS fn_top_addresses(INT);
DROP FUNCTION IF EXISTS fn_car_load(TIMESTAMP, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_driver_load(TIMESTAMP, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_route_demand(TIMESTAMP, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_driver_availability(INT, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_car_availability(INT, TIMESTAMP);
DROP FUNCTION IF EXISTS fn_driver_busy(INT, INT, TIMESTAMP, INT);
DROP FUNCTION IF EXISTS fn_car_busy(TEXT, INT, TIMESTAMP, INT);
DROP FUNCTION IF EXISTS route_gap(INT, INT);
DROP FUNCTION IF EXISTS fn_occupied(INT, INT);
DROP FUNCTION IF EXISTS trg_passenger_capacity();
DROP FUNCTION IF EXISTS trg_passenger_recount();
DROP FUNCTION IF EXISTS trg_trip_guard();
DROP FUNCTION IF EXISTS trg_trip_schedule();
DROP FUNCTION IF EXISTS trg_trip_protect_delete();

-- ---------------------------------------------------------------
-- 1. Таблицы
-- ---------------------------------------------------------------

-- Справочники
CREATE TABLE car (
    plate VARCHAR(12) PRIMARY KEY,                  -- госномер
    brand VARCHAR(40) NOT NULL,
    model VARCHAR(40) NOT NULL,
    seats INT NOT NULL CHECK (seats BETWEEN 1 AND 30)
);

CREATE TABLE driver (
    driver_id SERIAL PRIMARY KEY,
    full_name VARCHAR(100) NOT NULL,
    phone     VARCHAR(20) NOT NULL
);

-- Направление: пункт отправления и назначения; стоимость места задаёт администратор.
-- Обратное направление (Самара — Оренбург) хранится отдельной записью.
CREATE TABLE route (
    route_id    SERIAL PRIMARY KEY,
    origin      VARCHAR(60) NOT NULL,
    destination VARCHAR(60) NOT NULL,
    price       NUMERIC(10,2) NOT NULL CHECK (price >= 0),
    UNIQUE (origin, destination),
    CHECK (origin <> destination)
);

CREATE TABLE booking_status (
    status_id     SERIAL PRIMARY KEY,
    name          VARCHAR(40) NOT NULL UNIQUE,
    occupies_seat BOOLEAN NOT NULL                  -- учитывается ли в числе занятых мест
);

-- Пользователи системы
CREATE TABLE users (
    user_id       SERIAL PRIMARY KEY,
    email         VARCHAR(120) NOT NULL UNIQUE CHECK (email LIKE '%_@_%'),
    password_hash VARCHAR(255) NOT NULL,
    role          VARCHAR(12) NOT NULL DEFAULT 'passenger'
                  CHECK (role IN ('passenger', 'dispatcher', 'admin'))
);

-- Транзакционное ядро
CREATE TABLE trip (
    trip_id          SERIAL PRIMARY KEY,
    route_id         INT NOT NULL REFERENCES route(route_id) ON DELETE RESTRICT,
    plate            VARCHAR(12) NOT NULL REFERENCES car(plate)
                         ON UPDATE CASCADE ON DELETE RESTRICT,
    driver_id        INT NOT NULL REFERENCES driver(driver_id) ON DELETE RESTRICT,
    departure_time   TIMESTAMP NOT NULL,
    price            NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (price >= 0), -- копия цены направления
    passengers_count INT NOT NULL DEFAULT 0 CHECK (passengers_count >= 0),
    UNIQUE (plate, departure_time),
    UNIQUE (driver_id, departure_time)
);

CREATE TABLE passenger (
    passenger_id  SERIAL PRIMARY KEY,
    trip_id       INT NOT NULL REFERENCES trip(trip_id) ON DELETE CASCADE,
    user_id       INT REFERENCES users(user_id) ON DELETE SET NULL,  -- NULL: оформил диспетчер
    status_id     INT NOT NULL DEFAULT 1 REFERENCES booking_status(status_id),
    address       VARCHAR(200) NOT NULL,            -- адрес посадки
    pax_count     INT NOT NULL CHECK (pax_count BETWEEN 1 AND 30),
    -- телефон в формате +7 (9XX) XXX-XX-XX
    phone         VARCHAR(20) CHECK (phone ~ '^\+7 \(9[0-9]{2}\) [0-9]{3}-[0-9]{2}-[0-9]{2}$'),
    created_at    TIMESTAMP NOT NULL DEFAULT now(),
    notice_pending BOOLEAN NOT NULL DEFAULT FALSE   -- пассажиру показать уведомление об отмене
);

CREATE INDEX idx_passenger_trip ON passenger(trip_id);
CREATE INDEX idx_passenger_user ON passenger(user_id);
CREATE INDEX idx_trip_departure ON trip(departure_time);

-- Неподтверждённая бронь места не занимает
INSERT INTO booking_status(status_id, name, occupies_seat) VALUES
    (1, 'Ожидает подтверждения', FALSE),
    (2, 'Подтверждена',          TRUE),
    (3, 'Отменена',              FALSE);
SELECT setval('booking_status_status_id_seq', 3);

-- ---------------------------------------------------------------
-- 2. Вспомогательные функции
-- ---------------------------------------------------------------

-- Число занятых мест на рейсе (учитываются только подтверждённые брони)
CREATE FUNCTION fn_occupied(p_trip_id INT, p_exclude INT DEFAULT NULL)
RETURNS INT LANGUAGE sql AS $$
    SELECT COALESCE(SUM(p.pax_count), 0)::INT
    FROM passenger p
    JOIN booking_status s ON s.status_id = p.status_id
    WHERE p.trip_id = p_trip_id
      AND s.occupies_seat
      AND p.passenger_id IS DISTINCT FROM p_exclude;
$$;

-- Минимальный интервал между рейсами водителя/машины:
-- обратное направление – 12 часов, любое другое – 24 часа
CREATE FUNCTION route_gap(p_a INT, p_b INT) RETURNS INTERVAL LANGUAGE sql AS $$
    SELECT CASE WHEN EXISTS (
        SELECT 1 FROM route x
        JOIN route y ON x.origin = y.destination AND x.destination = y.origin
        WHERE x.route_id = p_a AND y.route_id = p_b)
    THEN INTERVAL '12 hours' ELSE INTERVAL '24 hours' END;
$$;

-- Занят ли водитель для нового рейса (p_exclude – рейс, который не учитывать)
CREATE FUNCTION fn_driver_busy(p_driver_id INT, p_route_id INT, p_departure TIMESTAMP,
                               p_exclude INT DEFAULT NULL)
RETURNS BOOLEAN LANGUAGE sql AS $$
    SELECT EXISTS (
        SELECT 1 FROM trip t
        WHERE t.driver_id = p_driver_id
          AND t.trip_id IS DISTINCT FROM p_exclude
          AND t.departure_time > p_departure - route_gap(t.route_id, p_route_id)
          AND t.departure_time < p_departure + route_gap(t.route_id, p_route_id));
$$;

-- Занята ли машина для нового рейса
CREATE FUNCTION fn_car_busy(p_plate TEXT, p_route_id INT, p_departure TIMESTAMP,
                            p_exclude INT DEFAULT NULL)
RETURNS BOOLEAN LANGUAGE sql AS $$
    SELECT EXISTS (
        SELECT 1 FROM trip t
        WHERE t.plate = p_plate
          AND t.trip_id IS DISTINCT FROM p_exclude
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
    FROM trip t JOIN car c ON c.plate = t.plate
    WHERE t.trip_id = NEW.trip_id;

    IF TG_OP = 'INSERT' AND v_departure <= now() THEN
        RAISE EXCEPTION 'Рейс уже отправился, регистрация пассажиров невозможна';
    END IF;

    SELECT occupies_seat INTO v_occupies FROM booking_status WHERE status_id = NEW.status_id;
    IF NOT v_occupies THEN
        RETURN NEW;               -- ожидающая и отменённая брони места не занимают
    END IF;

    IF fn_occupied(NEW.trip_id, NEW.passenger_id) + NEW.pax_count > v_seats THEN
        RAISE EXCEPTION 'Недостаточно мест: в машине % мест, занято %, добавляется %',
            v_seats, fn_occupied(NEW.trip_id, NEW.passenger_id), NEW.pax_count;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER passenger_capacity
BEFORE INSERT OR UPDATE ON passenger
FOR EACH ROW EXECUTE FUNCTION trg_passenger_capacity();

-- 3.2 Автоматический пересчёт trip.passengers_count
CREATE FUNCTION trg_passenger_recount() RETURNS trigger AS $$
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        UPDATE trip SET passengers_count = fn_occupied(OLD.trip_id) WHERE trip_id = OLD.trip_id;
    END IF;
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        UPDATE trip SET passengers_count = fn_occupied(NEW.trip_id) WHERE trip_id = NEW.trip_id;
    END IF;
    RETURN NULL;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER passenger_recount
AFTER INSERT OR UPDATE OR DELETE ON passenger
FOR EACH ROW EXECUTE FUNCTION trg_passenger_recount();

-- 3.3 Защита рейса: цена берётся из направления при создании и затем не меняется,
--     направление не меняется, счётчик пассажиров не задаётся вручную
CREATE FUNCTION trg_trip_guard() RETURNS trigger AS $$
DECLARE
    v_seats INT;
    v_used  INT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.passengers_count := 0;
        NEW.price := COALESCE((SELECT price FROM route WHERE route_id = NEW.route_id), 0);
    ELSE
        IF NEW.route_id <> OLD.route_id THEN
            RAISE EXCEPTION 'Направление рейса изменить нельзя';
        END IF;
        IF NEW.price <> OLD.price THEN
            RAISE EXCEPTION 'Стоимость места на рейсе изменить нельзя: она задаётся направлением при создании рейса';
        END IF;
        v_used := fn_occupied(NEW.trip_id);
        NEW.passengers_count := v_used;
        SELECT seats INTO v_seats FROM car WHERE plate = NEW.plate;
        IF v_used > v_seats THEN
            RAISE EXCEPTION 'В выбранной машине % мест, а на рейсе уже % пассажиров',
                v_seats, v_used;
        END IF;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trip_guard
BEFORE INSERT OR UPDATE ON trip
FOR EACH ROW EXECUTE FUNCTION trg_trip_guard();

-- 3.4 Расписание: рейс в будущем; интервал между рейсами водителя и машины
--     (то же направление – не менее 24 ч, обратное – не менее 12 ч)
CREATE FUNCTION trg_trip_schedule() RETURNS trigger AS $$
BEGIN
    IF TG_OP = 'INSERT' AND NEW.departure_time <= now() THEN
        RAISE EXCEPTION 'Время отправления должно быть в будущем';
    END IF;
    IF fn_driver_busy(NEW.driver_id, NEW.route_id, NEW.departure_time, NEW.trip_id) THEN
        RAISE EXCEPTION 'Водитель занят';
    END IF;
    IF fn_car_busy(NEW.plate, NEW.route_id, NEW.departure_time, NEW.trip_id) THEN
        RAISE EXCEPTION 'Машина занята';
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trip_schedule
BEFORE INSERT OR UPDATE OF route_id, plate, driver_id, departure_time ON trip
FOR EACH ROW EXECUTE FUNCTION trg_trip_schedule();

-- 3.5 Рейс с зарегистрированными пассажирами удалить нельзя
CREATE FUNCTION trg_trip_protect_delete() RETURNS trigger AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM passenger WHERE trip_id = OLD.trip_id AND status_id <> 3) THEN
        RAISE EXCEPTION 'Нельзя удалить рейс: на него уже зарегистрированы пассажиры';
    END IF;
    RETURN OLD;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trip_protect_delete
BEFORE DELETE ON trip
FOR EACH ROW EXECUTE FUNCTION trg_trip_protect_delete();

-- ---------------------------------------------------------------
-- 4. Хранимые процедуры и функции
-- ---------------------------------------------------------------

-- Создание рейса, возвращает его код (цена подставляется триггером из направления)
CREATE FUNCTION create_trip(p_route_id INT, p_plate TEXT, p_driver_id INT, p_departure TIMESTAMP)
RETURNS INT AS $$
DECLARE
    v_id INT;
BEGIN
    INSERT INTO trip(route_id, plate, driver_id, departure_time)
    VALUES (p_route_id, p_plate, p_driver_id, p_departure)
    RETURNING trip_id INTO v_id;
    RETURN v_id;
END $$ LANGUAGE plpgsql;

-- Регистрация пассажиров с адреса. Если такая заявка уже есть, количество суммируется.
-- p_confirm = TRUE (оформляет персонал): бронь сразу «Подтверждена».
CREATE PROCEDURE register_passengers(p_trip_id INT, p_user_id INT, p_address TEXT,
                                     p_count INT, p_phone TEXT, p_confirm BOOLEAN DEFAULT FALSE)
LANGUAGE plpgsql AS $$
DECLARE
    v_status INT := CASE WHEN p_confirm THEN 2 ELSE 1 END;
BEGIN
    IF p_count IS NULL OR p_count <= 0 THEN
        RAISE EXCEPTION 'Количество пассажиров должно быть положительным';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM trip WHERE trip_id = p_trip_id) THEN
        RAISE EXCEPTION 'Рейс не найден';
    END IF;

    UPDATE passenger SET pax_count = pax_count + p_count, phone = COALESCE(p_phone, phone)
    WHERE trip_id = p_trip_id
      AND address = p_address
      AND user_id IS NOT DISTINCT FROM p_user_id
      AND status_id = v_status;

    IF NOT FOUND THEN
        INSERT INTO passenger(trip_id, user_id, status_id, address, pax_count, phone)
        VALUES (p_trip_id, p_user_id, v_status, p_address, p_count, p_phone);
    END IF;
END $$;

-- Смена статуса бронирования. Отмена персоналом помечает бронь для уведомления пассажира.
CREATE PROCEDURE set_booking_status(p_passenger_id INT, p_status_id INT,
                                    p_by_staff BOOLEAN DEFAULT FALSE)
LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM booking_status WHERE status_id = p_status_id) THEN
        RAISE EXCEPTION 'Статус бронирования не найден';
    END IF;
    UPDATE passenger
    SET status_id = p_status_id,
        notice_pending = (p_status_id = 3 AND p_by_staff AND user_id IS NOT NULL)
    WHERE passenger_id = p_passenger_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Бронирование не найдено';
    END IF;
END $$;

-- Рейсы с фильтрами (NULL = без ограничения): период отправления, направление,
-- минимальное число свободных мест, диапазон цены места
CREATE FUNCTION fn_trips_by_period(p_from TIMESTAMP, p_to TIMESTAMP,
                                   p_route_id INT DEFAULT NULL, p_min_free INT DEFAULT NULL,
                                   p_min_price NUMERIC DEFAULT NULL, p_max_price NUMERIC DEFAULT NULL)
RETURNS TABLE(trip_id INT, route_name TEXT, departure_time TIMESTAMP, plate TEXT, car_name TEXT,
              driver TEXT, passengers INT, seats INT, free_seats INT, price NUMERIC,
              has_bookings BOOLEAN)
LANGUAGE sql AS $$
    SELECT t.trip_id, (r.origin || ' — ' || r.destination)::TEXT, t.departure_time,
           t.plate::TEXT, (c.brand || ' ' || c.model)::TEXT, d.full_name::TEXT,
           t.passengers_count, c.seats, c.seats - t.passengers_count, t.price,
           EXISTS (SELECT 1 FROM passenger p WHERE p.trip_id = t.trip_id AND p.status_id <> 3)
    FROM trip t
    JOIN route  r ON r.route_id  = t.route_id
    JOIN car    c ON c.plate     = t.plate
    JOIN driver d ON d.driver_id = t.driver_id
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
    SELECT d.driver_id, d.full_name::TEXT,
           NOT fn_driver_busy(d.driver_id, p_route_id, p_departure)
    FROM driver d
    ORDER BY d.full_name;
$$;

-- Машины и их доступность для нового рейса
CREATE FUNCTION fn_car_availability(p_route_id INT, p_departure TIMESTAMP)
RETURNS TABLE(plate TEXT, car TEXT, seats INT, is_free BOOLEAN)
LANGUAGE sql AS $$
    SELECT c.plate::TEXT, (c.brand || ' ' || c.model)::TEXT, c.seats,
           NOT fn_car_busy(c.plate, p_route_id, p_departure)
    FROM car c
    ORDER BY c.plate;
$$;

-- Бронирования выбранного рейса (для персонала)
CREATE FUNCTION fn_trip_passengers(p_trip_id INT)
RETURNS TABLE(passenger_id INT, address TEXT, pax_count INT, phone TEXT,
              status_id INT, status TEXT, client TEXT)
LANGUAGE sql AS $$
    SELECT p.passenger_id, p.address::TEXT, p.pax_count, p.phone::TEXT,
           p.status_id, s.name::TEXT, COALESCE(u.email, 'диспетчер')::TEXT
    FROM passenger p
    JOIN booking_status s ON s.status_id = p.status_id
    LEFT JOIN users u     ON u.user_id   = p.user_id
    WHERE p.trip_id = p_trip_id
    ORDER BY p.created_at, p.passenger_id;
$$;

-- Бронирования конкретного пользователя
CREATE FUNCTION fn_user_bookings(p_user_id INT)
RETURNS TABLE(passenger_id INT, trip_id INT, route_name TEXT, departure_time TIMESTAMP,
              address TEXT, pax_count INT, status_id INT, status TEXT,
              price NUMERIC, total NUMERIC)
LANGUAGE sql AS $$
    SELECT p.passenger_id, t.trip_id, (r.origin || ' — ' || r.destination)::TEXT,
           t.departure_time, p.address::TEXT, p.pax_count, p.status_id, s.name::TEXT,
           t.price, t.price * p.pax_count
    FROM passenger p
    JOIN trip t           ON t.trip_id   = p.trip_id
    JOIN route r          ON r.route_id  = t.route_id
    JOIN booking_status s ON s.status_id = p.status_id
    WHERE p.user_id = p_user_id
    ORDER BY t.departure_time DESC, p.passenger_id;
$$;

-- Уведомления пассажира об отмене бронирования персоналом
CREATE FUNCTION fn_user_notices(p_user_id INT)
RETURNS TABLE(passenger_id INT, route_name TEXT, departure_time TIMESTAMP,
              address TEXT, pax_count INT)
LANGUAGE sql AS $$
    SELECT p.passenger_id, (r.origin || ' — ' || r.destination)::TEXT,
           t.departure_time, p.address::TEXT, p.pax_count
    FROM passenger p
    JOIN trip t  ON t.trip_id  = p.trip_id
    JOIN route r ON r.route_id = t.route_id
    WHERE p.user_id = p_user_id AND p.notice_pending
    ORDER BY p.created_at;
$$;

-- Новые заявки пассажиров, ожидающие подтверждения (для уведомления персонала)
CREATE FUNCTION fn_pending_requests()
RETURNS TABLE(passenger_id INT, trip_id INT, route_name TEXT, departure_time TIMESTAMP,
              address TEXT, pax_count INT, phone TEXT, client TEXT)
LANGUAGE sql AS $$
    SELECT p.passenger_id, t.trip_id, (r.origin || ' — ' || r.destination)::TEXT,
           t.departure_time, p.address::TEXT, p.pax_count, p.phone::TEXT, u.email::TEXT
    FROM passenger p
    JOIN trip t  ON t.trip_id  = p.trip_id
    JOIN route r ON r.route_id = t.route_id
    JOIN users u ON u.user_id  = p.user_id
    WHERE p.status_id = 1 AND t.departure_time > now()
    ORDER BY p.created_at;
$$;

-- Загруженность водителей за период (число рейсов и перевезённых пассажиров)
CREATE FUNCTION fn_driver_load(p_from TIMESTAMP, p_to TIMESTAMP)
RETURNS TABLE(driver TEXT, trips BIGINT, passengers BIGINT)
LANGUAGE sql AS $$
    SELECT d.full_name::TEXT, COUNT(t.trip_id),
           COALESCE(SUM(t.passengers_count), 0)::BIGINT
    FROM driver d
    LEFT JOIN trip t ON t.driver_id = d.driver_id
         AND (p_from IS NULL OR t.departure_time >= p_from)
         AND (p_to   IS NULL OR t.departure_time <  p_to)
    GROUP BY d.driver_id, d.full_name
    ORDER BY 2 DESC, 1;
$$;

-- Загруженность машин за период
CREATE FUNCTION fn_car_load(p_from TIMESTAMP, p_to TIMESTAMP)
RETURNS TABLE(plate TEXT, car TEXT, trips BIGINT, passengers BIGINT)
LANGUAGE sql AS $$
    SELECT c.plate::TEXT, (c.brand || ' ' || c.model)::TEXT, COUNT(t.trip_id),
           COALESCE(SUM(t.passengers_count), 0)::BIGINT
    FROM car c
    LEFT JOIN trip t ON t.plate = c.plate
         AND (p_from IS NULL OR t.departure_time >= p_from)
         AND (p_to   IS NULL OR t.departure_time <  p_to)
    GROUP BY c.plate, c.brand, c.model
    ORDER BY 3 DESC, 1;
$$;

-- Востребованность направлений за период: рейсов, пассажиров и пассажиров на рейс
CREATE FUNCTION fn_route_demand(p_from TIMESTAMP, p_to TIMESTAMP)
RETURNS TABLE(route_name TEXT, trips BIGINT, passengers BIGINT, avg_passengers NUMERIC)
LANGUAGE sql AS $$
    SELECT (r.origin || ' — ' || r.destination)::TEXT, COUNT(t.trip_id),
           COALESCE(SUM(t.passengers_count), 0)::BIGINT,
           COALESCE(ROUND(AVG(t.passengers_count), 1), 0)
    FROM route r
    LEFT JOIN trip t ON t.route_id = r.route_id
         AND (p_from IS NULL OR t.departure_time >= p_from)
         AND (p_to   IS NULL OR t.departure_time <  p_to)
    GROUP BY r.route_id, r.origin, r.destination
    ORDER BY 2 DESC, 1;
$$;

-- ---------------------------------------------------------------
-- 5. Тестовые данные (даты рейсов считаются от текущего дня)
-- ---------------------------------------------------------------
INSERT INTO car(plate, brand, model, seats) VALUES
    ('А123ВС56', 'ГАЗ',        'Газель Next',     13),
    ('В456КМ56', 'Ford',       'Transit',         16),
    ('Е789НТ56', 'Mercedes',   'Sprinter',        18),
    ('К321ОР56', 'ГАЗ',        'Газель Business',  8),
    ('М654ТУ56', 'Volkswagen', 'Crafter',         19),
    ('О987ХВ56', 'Peugeot',    'Boxer',           15),
    ('Р147АЕ56', 'Iveco',      'Daily',           20);

INSERT INTO driver(full_name, phone) VALUES
    ('Петров Алексей Иванович',      '+7 (912) 000-11-22'),
    ('Сидоров Дмитрий Сергеевич',    '+7 (922) 333-44-55'),
    ('Кузнецов Игорь Павлович',      '+7 (932) 666-77-88'),
    ('Морозов Сергей Владимирович',  '+7 (903) 412-89-10'),
    ('Волков Андрей Николаевич',     '+7 (905) 741-25-36'),
    ('Новиков Евгений Александрович','+7 (919) 852-96-41');

INSERT INTO route(origin, destination, price) VALUES
    ('Оренбург',     'Орск',         1000),   -- 1
    ('Орск',         'Оренбург',     1000),   -- 2
    ('Оренбург',     'Самара',       2500),   -- 3
    ('Самара',       'Оренбург',     2500),   -- 4
    ('Оренбург',     'Уфа',          2000),   -- 5
    ('Уфа',          'Оренбург',     2000),   -- 6
    ('Оренбург',     'Бузулук',      1200),   -- 7
    ('Бузулук',      'Оренбург',     1200),   -- 8
    ('Оренбург',     'Соль-Илецк',    450),   -- 9
    ('Соль-Илецк',   'Оренбург',      450),   -- 10
    ('Оренбург',     'Екатеринбург', 3800),   -- 11
    ('Екатеринбург', 'Оренбург',     3800);   -- 12

INSERT INTO users(email, password_hash, role) VALUES
    ('admin@taxi.local',
     'pbkdf2:sha256:600000$777fb2367b03d220$87585fff15edc9625fe1240f394888ece531bab7ea08eb546c0b0fd29b1a45c4',
     'admin'),        -- 1
    ('dispatcher@taxi.local',
     'pbkdf2:sha256:600000$d98aa1117106d16c$6292c7224338564dd874c5b90537e68f299516551b42178ccc94a80d7e4bd9e8',
     'dispatcher'),   -- 2
    ('client@taxi.local',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b',
     'passenger'),    -- 3
    ('ivanova.elena@mail.ru',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b',
     'passenger'),    -- 4
    ('smirnov.pavel@yandex.ru',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b',
     'passenger'),    -- 5
    ('kozlova.anna@gmail.com',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b',
     'passenger'),    -- 6
    ('fedorov.maks@bk.ru',
     'pbkdf2:sha256:600000$fcf876aa8f0ce0c1$32806f8a971e62ce53a9e72deba474d1316974264403b5608e212b980001426b',
     'passenger');    -- 7

-- Рейсы соблюдают правила расписания (12 ч для обратного направления, 24 ч для прочих)
INSERT INTO trip(route_id, plate, driver_id, departure_time) VALUES
    (1,  'А123ВС56', 1, date_trunc('day', now()) + interval '1 day 7 hours 30 minutes'),
    (3,  'В456КМ56', 2, date_trunc('day', now()) + interval '1 day 9 hours'),
    (5,  'Е789НТ56', 3, date_trunc('day', now()) + interval '2 days 6 hours 45 minutes'),
    (2,  'А123ВС56', 1, date_trunc('day', now()) + interval '1 day 20 hours'),
    (1,  'К321ОР56', 2, date_trunc('day', now()) + interval '3 days 12 hours'),
    (7,  'М654ТУ56', 4, date_trunc('day', now()) + interval '1 day 10 hours 15 minutes'),
    (8,  'М654ТУ56', 4, date_trunc('day', now()) + interval '1 day 22 hours 30 minutes'),
    (9,  'О987ХВ56', 5, date_trunc('day', now()) + interval '1 day 11 hours'),
    (10, 'О987ХВ56', 5, date_trunc('day', now()) + interval '2 days 0 hours'),
    (11, 'Р147АЕ56', 6, date_trunc('day', now()) + interval '2 days 18 hours'),
    (12, 'Р147АЕ56', 6, date_trunc('day', now()) + interval '3 days 8 hours'),
    (4,  'В456КМ56', 2, date_trunc('day', now()) + interval '2 days 9 hours'),
    (6,  'Е789НТ56', 3, date_trunc('day', now()) + interval '3 days 19 hours 30 minutes');

CALL register_passengers(1, NULL, 'г. Оренбург, ул. Победы, д. 12',          3, '+7 (900) 111-22-33', TRUE);
CALL register_passengers(1, NULL, 'г. Оренбург, ул. Дзержинского, д. 8',     2, '+7 (900) 111-22-34', TRUE);
CALL register_passengers(1, NULL, 'г. Оренбург, ул. Родимцева, д. 5',        4, '+7 (900) 111-22-35', TRUE);
CALL register_passengers(1, 3,    'г. Оренбург, ул. Терешковой, д. 20',      2, '+7 (900) 555-66-77', TRUE);

CALL register_passengers(2, NULL, 'г. Оренбург, ул. Победы, д. 12',          2, '+7 (900) 222-33-44', TRUE);
CALL register_passengers(2, NULL, 'г. Оренбург, ул. Терешковой, д. 20',      5, '+7 (900) 222-33-45', TRUE);
CALL register_passengers(2, 4,    'г. Оренбург, ул. Чкалова, д. 33',         6, '+7 (901) 445-12-89', TRUE);
CALL register_passengers(2, 5,    'г. Оренбург, ул. Гагарина, д. 45',        2, '+7 (902) 784-19-03', TRUE);

CALL register_passengers(3, NULL, 'г. Оренбург, ул. Тополиная, д. 4',        7, '+7 (900) 333-44-55', TRUE);
CALL register_passengers(3, 6,    'г. Оренбург, ул. Победы, д. 12',          4, '+7 (903) 612-88-40', TRUE);
CALL register_passengers(3, 7,    'г. Оренбург, ул. Салмышская, д. 54',      3, '+7 (904) 991-02-17', TRUE);

CALL register_passengers(4, NULL, 'г. Орск, ул. Ленина, д. 42',   5, '+7 (900) 444-55-66', TRUE);
CALL register_passengers(4, NULL, 'г. Орск, ул. Станиславского, д. 15',  3, '+7 (900) 444-55-67', TRUE);

CALL register_passengers(5, NULL, 'г. Оренбург, ул. Новая, д. 14',           4, '+7 (905) 120-34-56', TRUE);
CALL register_passengers(5, 3,    'г. Оренбург, ул. Победы, д. 12',          2, '+7 (900) 555-66-77', FALSE);

CALL register_passengers(6, 4,    'г. Оренбург, ул. Чкалова, д. 33',         3, '+7 (901) 445-12-89', TRUE);
CALL register_passengers(6, NULL, 'г. Оренбург, ул. Володарского, д. 18',    5, '+7 (906) 231-45-78', TRUE);
CALL register_passengers(6, 5,    'г. Оренбург, ул. Гагарина, д. 45',        4, '+7 (902) 784-19-03', TRUE);

CALL register_passengers(7, NULL, 'г. Бузулук, ул. Чапаева, д. 7',6, '+7 (908) 543-21-90', TRUE);
CALL register_passengers(7, 4,    'г. Бузулук, ул. Первомайская, д. 12',      3, '+7 (901) 445-12-89', TRUE);

CALL register_passengers(8, NULL, 'г. Оренбург, ул. Терешковой, д. 20',      6, '+7 (909) 876-54-32', TRUE);
CALL register_passengers(8, 6,    'г. Оренбург, ул. Победы, д. 12',          4, '+7 (903) 612-88-40', TRUE);
CALL register_passengers(8, 7,    'г. Оренбург, ул. Салмышская, д. 54',      3, '+7 (904) 991-02-17', FALSE);

CALL register_passengers(9, NULL, 'г. Оренбург, ул. Персиянова, д. 10',      7, '+7 (912) 345-67-81', TRUE);

CALL register_passengers(10, 5,   'г. Оренбург, ул. Гагарина, д. 45',        3, '+7 (902) 784-19-03', TRUE);
CALL register_passengers(10, NULL,'г. Оренбург, ул. Родимцева, д. 5',        8, '+7 (919) 222-77-11', TRUE);
CALL register_passengers(10, 3,   'г. Оренбург, ул. Терешковой, д. 20',      2, '+7 (900) 555-66-77', FALSE);

CALL register_passengers(11, NULL,'г. Екатеринбург, ул. Малышева, д. 51',  6, '+7 (922) 111-90-80', TRUE);
CALL register_passengers(12, 6,   'г. Оренбург, ул. Московская, д. 17',    4, '+7 (903) 612-88-40', TRUE);
CALL register_passengers(13, 7,   'г. Уфа, ул. Октября, д. 34',   5, '+7 (904) 991-02-17', TRUE);

CALL register_passengers(3, 3, 'г. Оренбург, ул. Победы, д. 12', 1, '+7 (900) 555-66-77', FALSE);

DO $$
DECLARE
    v_pid INT;
BEGIN
    SELECT MAX(passenger_id) INTO v_pid
    FROM passenger
    WHERE trip_id = 3 AND user_id = 3;

    IF v_pid IS NOT NULL THEN
        CALL set_booking_status(v_pid, 3, TRUE);
    END IF;
END $$;