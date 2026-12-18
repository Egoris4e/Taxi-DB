import base64
import os
import re
from datetime import date, datetime, timedelta
from decimal import Decimal, InvalidOperation
from functools import wraps

from flask import (Flask, Response, abort, flash, g, jsonify, redirect, render_template,
                   request, session, url_for)
from sqlalchemy import select, text
from sqlalchemy.exc import SQLAlchemyError
from werkzeug.security import check_password_hash, generate_password_hash

from models import Car, Driver, Passenger, Route, Session, Trip, User

app = Flask(__name__)
app.secret_key = os.getenv("SECRET_KEY", "dev-secret-change-me")

STATUS_CONFIRMED, STATUS_CANCELLED = 2, 3
ROLE_LABELS = {"admin": "администратор", "dispatcher": "диспетчер", "passenger": "пассажир"}

HEADERS = {
    "plate": "Госномер", "brand": "Марка", "model": "Модель", "seats": "Мест",
    "full_name": "ФИО", "phone": "Телефон",
    "origin": "Откуда", "destination": "Куда", "price": "Стоимость места, ₽",
}
app.jinja_env.filters["hdr"] = lambda key: HEADERS.get(key, key)
app.jinja_env.filters["role_label"] = lambda role: ROLE_LABELS.get(role, role)
app.jinja_env.filters["dt"] = lambda v: v.strftime("%d.%m.%Y %H:%M") if v else ""

CONSTRAINT_MESSAGES = {
    "23503": "Нарушена связь между таблицами: запись используется в других данных "
             "или ссылается на несуществующую запись",
    "23505": "Такая запись уже существует (нарушена уникальность)",
    "23514": "Значение не проходит проверку ограничения",
    "23502": "Не заполнено обязательное поле",
}

PHONE_HINT = "Введите номер в формате +7 (9XX) XXX-XX-XX"


# ---------- проверка и разбор введённых данных ----------

class FormError(ValueError):
    """Ошибка ввода с сообщением, которое показывается пользователю."""


def parse_money(raw):
    """Денежная сумма (допускается запятая)."""
    try:
        value = Decimal(str(raw).strip().replace(",", "."))
    except InvalidOperation:
        raise FormError("Введите корректную сумму")
    if not value.is_finite() or value < 0 or value >= 10 ** 8:
        raise FormError("Введите корректную сумму")
    return value


def normalize_phone(raw):
    """Российский номер: +7, затем 9 и ещё 9 цифр. Приводит к виду +7 (9XX) XXX-XX-XX."""
    s = (raw or "").strip()
    digits = re.sub(r"\D", "", s)
    if (not re.fullmatch(r"\+7[\d\s()\-]*", s) or len(digits) != 11 or digits[1] != "9"):
        raise FormError(PHONE_HINT)
    return f"+7 ({digits[1:4]}) {digits[4:7]}-{digits[7:9]}-{digits[9:11]}"


# Приставки, которые пользователь может ввести сам («г. Оренбург», «ул. Победы», «д. 12», «кв. 5»)
RE_CITY = re.compile(r"^(г\.|г\s+|город\s+)", re.I)
RE_STREET = re.compile(r"^(ул\.|ул\s+|улица\s+)", re.I)
RE_HOUSE = re.compile(r"^(д\.|д\s+|дом\s+)", re.I)
RE_APARTMENT = re.compile(r"^(кв\.|кв\s+|квартира\s+)", re.I)


def compose_address(city, street, house, apartment):
    """Адрес посадки в виде «г. Город, ул. Улица, д. 1, кв. 2» (квартира необязательна)."""
    c = RE_CITY.sub("", (city or "").strip()).strip()
    s = RE_STREET.sub("", (street or "").strip()).strip()
    h = RE_HOUSE.sub("", (house or "").strip()).strip()
    a = RE_APARTMENT.sub("", (apartment or "").strip()).strip()
    if not (c and s and h):
        raise FormError("Укажите город, улицу и номер дома")
    address = f"г. {c}, ул. {s}, д. {h}" + (f", кв. {a}" if a else "")
    if len(address) > 200:
        raise FormError("Адрес слишком длинный")
    return address


SPLIT_RE = re.compile(r"[\s\-—–]+")
HAS_LETTER_RE = re.compile(r"[^\W\d_]")


def search_tokens(search):
    """Слова поискового запроса без учёта регистра (casefold корректен для кириллицы)."""
    return [t for t in SPLIT_RE.split(search.casefold()) if t]


def search_words(values):
    """Слова с буквами из значений: варианты дополнения в строке поиска."""
    words = set()
    for v in values:
        words.update(w for w in SPLIT_RE.split(str(v)) if len(w) >= 2 and HAS_LETTER_RE.search(w))
    return sorted(words, key=str.casefold)


def apply_filters(rows, filters, values, skip=None):
    """Применяет фильтры справочника; фильтр skip пропускается (для вариантов его списка)."""
    for f in filters:
        v = values.get(f["key"])
        if f["key"] == skip or v is None:
            continue
        col = f["col"]
        if f["kind"] == "select":
            rows = [r for r in rows if str(r[col]) == v]
        elif f["kind"] == "min":
            rows = [r for r in rows if r[col] >= v]
        else:
            rows = [r for r in rows if r[col] <= v]
    return rows


# Справочники с универсальным CRUD на базе ORM.
# cols: (имя колонки, функция преобразования строки из формы); attrs: HTML-атрибуты поля ввода
TABLES = {
    "cars": dict(title="Машины", model=Car, pk="plate", pk_type=str, auto=False,
                 cols=[("plate", str), ("brand", str), ("model", str), ("seats", int)],
                 attrs={"seats": 'type="number" min="1" max="30"'},
                 search=["plate", "brand", "model"], hint="например, Газель",
                 filters=[dict(key="brand", label="Марка", kind="select", col="brand"),
                          dict(key="model", label="Модель", kind="select", col="model"),
                          dict(key="smin", label="Мест от", kind="min", col="seats", cast=int,
                               attrs='type="number" min="1"'),
                          dict(key="smax", label="Мест до", kind="max", col="seats", cast=int,
                               attrs='type="number" min="1"')]),
    "drivers": dict(title="Водители", model=Driver, pk="driver_id", pk_type=int, auto=True,
                    cols=[("driver_id", int), ("full_name", str), ("phone", str)],
                    attrs={}, search=["full_name", "phone"], hint="например, Петров",
                    filters=[dict(key="name", label="ФИО", kind="select", col="full_name"),
                             dict(key="phone", label="Телефон", kind="select", col="phone")]),
    "routes": dict(title="Направления", model=Route, pk="route_id", pk_type=int, auto=True,
                   cols=[("route_id", int), ("origin", str), ("destination", str),
                         ("price", parse_money)],
                   attrs={"price": 'type="number" min="0" step="0.01"'},
                   search=["origin", "destination"], hint="например, Орск",
                   filters=[dict(key="origin", label="Откуда", kind="select", col="origin"),
                            dict(key="destination", label="Куда", kind="select", col="destination"),
                            dict(key="pmin", label="Цена от, ₽", kind="min", col="price",
                                 cast=parse_money, attrs='type="number" min="0" step="0.01"'),
                            dict(key="pmax", label="Цена до, ₽", kind="max", col="price",
                                 cast=parse_money, attrs='type="number" min="0" step="0.01"')]),
}


# ---------- вспомогательные функции ----------

def db_message(e):
    """Читаемое сообщение об ошибке БД, в том числе из триггеров и процедур."""
    orig = getattr(e, "orig", None)
    code = getattr(orig, "pgcode", None)
    if code in CONSTRAINT_MESSAGES:
        return CONSTRAINT_MESSAGES[code]
    msg = getattr(getattr(orig, "diag", None), "message_primary", None)
    return msg or f"Ошибка базы данных: {orig or e}"


def run(action, ok=None):
    """Выполняет действие в транзакции; ошибки показывает пользователю."""
    try:
        action()
        Session.commit()
        if ok:
            flash(ok, "ok")
        return True
    except SQLAlchemyError as e:
        Session.rollback()
        flash(db_message(e), "error")
    except FormError as e:
        Session.rollback()
        flash(str(e), "error")
    except ValueError:
        Session.rollback()
        flash("Проверьте формат введённых данных", "error")
    return False


def q(sql, **params):
    """SELECT: возвращает (список колонок, список строк-словарей)."""
    try:
        res = Session.execute(text(sql), params)
        return list(res.keys()), [dict(r) for r in res.mappings().all()]
    except SQLAlchemyError as e:
        Session.rollback()
        flash(db_message(e), "error")
        return [], []


def val(name, source=None):
    """Значение поля формы/запроса: пустая строка -> None."""
    s = (request.form if source is None else source).get(name, "").strip()
    return s or None


def arg(name):
    return val(name, request.args)


def arg_int(name):
    v = arg(name)
    return int(v) if v else None


def arg_money(name):
    return parse_money(arg(name)) if arg(name) else None


def num(name):
    return int(request.form.get(name, ""))


def conv(cast, raw):
    raw = (raw or "").strip()
    return cast(raw) if raw else None


def safe_back(default):
    back = request.form.get("back", "")
    return back if back.startswith("/") and not back.startswith("//") else default


# ---------- авторизация и роли ----------

@app.before_request
def load_user():
    g.user = None
    uid = session.get("user_id")
    if uid:
        try:
            g.user = Session.get(User, uid)
        except SQLAlchemyError:
            Session.rollback()
        if g.user is None:
            session.clear()


@app.teardown_appcontext
def shutdown_session(_exc):
    Session.remove()


def login_required(view):
    @wraps(view)
    def wrapper(*args, **kwargs):
        if not g.user:
            flash("Войдите в систему", "error")
            return redirect(url_for("login"))
        return view(*args, **kwargs)
    return wrapper


def staff_required(view):
    """Диспетчер или администратор."""
    @wraps(view)
    def wrapper(*args, **kwargs):
        if not g.user:
            flash("Войдите в систему", "error")
            return redirect(url_for("login"))
        if not g.user.is_staff:
            abort(403)
        return view(*args, **kwargs)
    return wrapper


def admin_required(view):
    @wraps(view)
    def wrapper(*args, **kwargs):
        if not g.user:
            flash("Войдите в систему", "error")
            return redirect(url_for("login"))
        if not g.user.is_admin:
            abort(403)
        return view(*args, **kwargs)
    return wrapper


@app.errorhandler(403)
def forbidden(_e):
    flash("Недостаточно прав для этого действия", "error")
    return redirect(url_for("trips"))


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        email = (val("email") or "").lower()
        password = request.form.get("password", "")
        try:
            user = Session.scalar(select(User).where(User.email == email))
        except SQLAlchemyError as e:
            Session.rollback()
            flash(db_message(e), "error")
            return render_template("login.html")
        if user and check_password_hash(user.password_hash, password):
            session.clear()
            session["user_id"] = user.user_id
            return redirect(url_for("trips"))
        flash("Неверный email или пароль", "error")
    return render_template("login.html")


@app.route("/register", methods=["GET", "POST"])
def register():
    if request.method == "POST":
        email = (val("email") or "").lower()
        password = request.form.get("password", "")
        if "@" not in email or len(password) < 6:
            flash("Укажите корректный email и пароль не короче 6 символов", "error")
        elif password != request.form.get("password2", ""):
            flash("Пароли не совпадают", "error")
        else:
            def add():
                Session.add(User(email=email, role="passenger",
                                 password_hash=generate_password_hash(password, method="pbkdf2:sha256")))
            if run(add, "Регистрация выполнена, теперь войдите в систему"):
                return redirect(url_for("login"))
    return render_template("register.html")


@app.post("/logout")
def logout():
    session.clear()
    return redirect(url_for("trips"))


# ---------- справочники: машины, водители, направления ----------

@app.route("/")
def index():
    return redirect(url_for("trips"))


def directory_view(t):
    """Строки справочника с учётом поиска и фильтров, данные формы фильтров и подсказки поиска.

    Варианты каждого выпадающего фильтра – только те значения, которые есть в списке
    после поиска и остальных фильтров (без самого этого фильтра).
    """
    objs = Session.scalars(select(t["model"]).order_by(getattr(t["model"], t["pk"]))).all()
    rows = [{c: getattr(o, c) for c, _ in t["cols"]} for o in objs]
    search = (arg("q") or "").strip()
    tokens, fields, filters = search_tokens(search), t["search"], t["filters"]
    searched = [r for r in rows if not tokens or
                all(tk in " ".join(str(r[f]) for f in fields).casefold() for tk in tokens)]

    values = {}
    for f in filters:
        raw = arg(f["key"])
        try:
            values[f["key"]] = (raw if f["kind"] == "select" else f["cast"](raw)) if raw else None
        except ValueError:
            flash("Проверьте значения фильтров", "error")
            values[f["key"]] = None
    options = {}
    for _ in range(3):                        # выбранное значение, которого нет в списке, сбрасывается
        stable = True
        for f in filters:
            if f["kind"] != "select":
                continue
            options[f["key"]] = sorted(
                {str(r[f["col"]]) for r in apply_filters(searched, filters, values, skip=f["key"])},
                key=str.casefold)
            if values[f["key"]] is not None and values[f["key"]] not in options[f["key"]]:
                values[f["key"]] = None
                stable = False
        if stable:
            break

    ui = [dict(key=f["key"], label=f["label"], kind=f["kind"], attrs=f.get("attrs", ""),
               options=options.get(f["key"], []),
               value=(arg(f["key"]) or "") if values[f["key"]] is not None else "")
          for f in filters]
    flt = dict(q=search, fields=ui, active=sum(1 for v in values.values() if v is not None))
    return apply_filters(searched, filters, values), flt, search_words(r[f] for r in rows for f in fields)


@app.route("/<any(cars,drivers,routes):name>")
@staff_required
def crud_list(name):
    t = TABLES[name]
    try:
        rows, flt, words = directory_view(t)
    except SQLAlchemyError as e:
        Session.rollback()
        flash(db_message(e), "error")
        rows, flt, words = [], dict(q="", fields=[], active=0), []
    # диспетчер справочники только просматривает, изменять может администратор
    return render_template("crud.html", name=name, t=t, rows=rows, flt=flt, words=words,
                           can_edit=g.user.is_admin)


@app.post("/<any(cars,drivers,routes):name>/add")
@admin_required
def crud_add(name):
    t = TABLES[name]

    def act():
        data = {c: conv(cast, request.form.get(c))
                for c, cast in t["cols"] if not (t["auto"] and c == t["pk"])}
        Session.add(t["model"](**data))
    run(act, "Запись добавлена")
    return redirect(url_for("crud_list", name=name))


@app.post("/<any(cars,drivers,routes):name>/<key>/update")
@admin_required
def crud_update(name, key):
    t = TABLES[name]

    def act():
        obj = Session.get(t["model"], t["pk_type"](key))
        if obj is None:
            abort(404)
        for c, cast in t["cols"]:
            if c != t["pk"]:                       # ключ не меняем
                setattr(obj, c, conv(cast, request.form.get(c)))
    run(act, "Запись обновлена")
    return redirect(url_for("crud_list", name=name))


@app.post("/<any(cars,drivers,routes):name>/<key>/delete")
@admin_required
def crud_delete(name, key):
    t = TABLES[name]

    def act():
        obj = Session.get(t["model"], t["pk_type"](key))
        if obj is not None:
            Session.delete(obj)
    run(act, "Запись удалена")
    return redirect(url_for("crud_list", name=name))


# ---------- рейсы ----------

def route_words(routes):
    """Слова из названий направлений для подсказок в поиске."""
    words = set()
    for r in routes:
        for part in (r.origin, r.destination):
            words.update(w for w in re.split(r"[\s\-—–]+", part) if len(w) >= 2)
    return sorted(words, key=str.casefold)


@app.route("/trips")
def trips():
    staff = bool(g.user and g.user.is_staff)
    today = date.today()
    d_from, d_to, search = arg("from"), arg("to"), (arg("q") or "")
    try:
        min_free = arg_int("free")
        price_min, price_max = arg_money("pmin"), arg_money("pmax")
    except ValueError:
        flash("Проверьте значения фильтров", "error")
        min_free = price_min = price_max = None

    # границы даты отправления: «с» не раньше текущей даты, «по» не раньше «с»
    try:
        from_date = date.fromisoformat(d_from) if d_from else None
        to_date = date.fromisoformat(d_to) if d_to else None
    except ValueError:
        flash("Неверный формат даты", "error")
        from_date = to_date = None
    if from_date and from_date < today:
        flash("Нижняя граница даты отправления не может быть раньше текущей даты", "error")
        from_date = None
    if to_date and to_date < (from_date or today):
        flash("Верхняя граница даты отправления не может быть раньше нижней", "error")
        to_date = None

    eff_from = from_date.isoformat() if from_date else None
    if not staff:                              # пассажирам показываем только предстоящие рейсы
        now_s = datetime.now().strftime("%Y-%m-%d %H:%M")
        eff_from = max(eff_from, now_s) if eff_from else now_s
    eff_to = (to_date + timedelta(days=1)).isoformat() if to_date else None   # «по» включительно

    _, rows = q("SELECT * FROM fn_trips_by_period(CAST(:f AS timestamp), CAST(:t AS timestamp), "
                "CAST(NULL AS int), CAST(:free AS int), CAST(:pmin AS numeric), CAST(:pmax AS numeric))",
                f=eff_from, t=eff_to, free=min_free, pmin=price_min, pmax=price_max)

    # поиск по направлению: все введённые слова должны встречаться в названии
    # (без учёта регистра; casefold корректен для кириллицы при любой локали БД)
    tokens = search_tokens(search)
    if tokens:
        rows = [r for r in rows if all(t in r["route_name"].casefold() for t in tokens)]

    # варианты фильтра «Направление» – только направления из текущего списка рейсов
    route_options = sorted({r["route_name"] for r in rows}, key=str.casefold)
    selected_route = arg("route")
    if selected_route not in route_options:
        selected_route = None
    if selected_route:
        rows = [r for r in rows if r["route_name"] == selected_route]

    routes, pending, notices = [], [], []
    try:
        routes = Session.scalars(select(Route).order_by(Route.origin, Route.destination)).all()
    except SQLAlchemyError as e:
        Session.rollback()
        flash(db_message(e), "error")
    if staff:                                  # новые заявки, чтобы диспетчер их не пропустил
        _, pending = q("SELECT * FROM fn_pending_requests()")
    elif g.user:                               # отмены бронирований персоналом
        _, notices = q("SELECT * FROM fn_user_notices(:u)", u=g.user.user_id)

    values = dict(route=selected_route or "", d_from=from_date.isoformat() if from_date else "",
                  d_to=to_date.isoformat() if to_date else "", free=arg("free") or "",
                  pmin=arg("pmin") or "", pmax=arg("pmax") or "")
    flt = dict(values, q=search.strip(), active=sum(1 for v in values.values() if v))
    return render_template("trips.html", rows=rows, routes=routes, words=route_words(routes),
                           route_options=route_options, flt=flt, today=today.isoformat(),
                           pending=pending, notices=notices)


@app.route("/api/availability")
def api_availability():
    """Свободные водители и машины для нового рейса (с учётом правил расписания)."""
    if not (g.user and g.user.is_staff):
        return jsonify(error="Недостаточно прав"), 403
    try:
        route_id = int(request.args.get("route", ""))
        departure = datetime.fromisoformat(request.args.get("departure", ""))
    except ValueError:
        return jsonify(error="Укажите направление и время отправления"), 400
    params = dict(r=route_id, d=departure.isoformat(timespec="minutes"))
    try:
        route = Session.get(Route, route_id)
        drivers = Session.execute(
            text("SELECT * FROM fn_driver_availability(:r, CAST(:d AS timestamp))"), params).mappings().all()
        cars = Session.execute(
            text("SELECT * FROM fn_car_availability(:r, CAST(:d AS timestamp))"), params).mappings().all()
    except SQLAlchemyError as e:
        Session.rollback()
        return jsonify(error=db_message(e)), 500
    if route is None:
        return jsonify(error="Направление не найдено"), 404
    return jsonify(
        price=str(route.price),
        drivers=[dict(id=d["driver_id"], name=d["full_name"], free=d["is_free"]) for d in drivers],
        cars=[dict(plate=c["plate"], name=f'{c["car"]} ({c["plate"]}), мест: {c["seats"]}',
                   free=c["is_free"]) for c in cars])


@app.post("/trips/create")
@staff_required
def trip_create():
    run(lambda: Session.execute(
        text("SELECT create_trip(:r, :p, :d, CAST(:dep AS timestamp))"),
        dict(r=num("route_id"), p=val("plate"), d=num("driver_id"), dep=val("departure"))),
        "Рейс создан")
    return redirect(url_for("trips"))


@app.post("/trips/<int:trip_id>/delete")
@staff_required
def trip_delete(trip_id):
    def act():
        obj = Session.get(Trip, trip_id)
        if obj is not None:
            Session.delete(obj)    # триггер запрещает удаление рейса с пассажирами
    run(act, "Рейс удалён")
    return redirect(url_for("trips"))


# ---------- страница рейса: бронирование и управление пассажирами ----------

def driver_phone_for(trip_id):
    """Телефон водителя рейса: видят персонал и пассажир с подтверждённой бронью на этот рейс."""
    try:
        if not g.user.is_staff:
            confirmed = Session.scalar(
                select(Passenger.passenger_id)
                .where(Passenger.trip_id == trip_id, Passenger.user_id == g.user.user_id,
                       Passenger.status_id == STATUS_CONFIRMED).limit(1))
            if confirmed is None:
                return None
        trip = Session.get(Trip, trip_id)
        return trip.driver.phone if trip else None
    except SQLAlchemyError as e:
        Session.rollback()
        flash(db_message(e), "error")
        return None


@app.route("/trips/<int:trip_id>")
@login_required
def trip_detail(trip_id):
    _, found = q("SELECT * FROM fn_trips_by_period(CAST(NULL AS timestamp), CAST(NULL AS timestamp)) "
                 "WHERE trip_id = :id", id=trip_id)
    if not found:
        abort(404)
    passengers = []
    if g.user.is_staff:
        _, passengers = q("SELECT * FROM fn_trip_passengers(:id)", id=trip_id)
    return render_template("trip.html", trip=found[0], passengers=passengers,
                           driver_phone=driver_phone_for(trip_id),
                           departed=found[0]["departure_time"] <= datetime.now())


@app.post("/trips/<int:trip_id>/book")
@login_required
def book(trip_id):
    staff = g.user.is_staff

    def act():
        address = compose_address(request.form.get("city"), request.form.get("street"),
                                  request.form.get("house"), request.form.get("apartment"))
        phone = normalize_phone(request.form.get("phone"))
        Session.execute(
            text("CALL register_passengers(:trip, CAST(:uid AS INT), :addr, :cnt, :phone, :conf)"),
            dict(trip=trip_id, uid=None if staff else g.user.user_id, addr=address,
                 cnt=num("count"), phone=phone, conf=staff))
    ok = run(act, "Пассажиры зарегистрированы" if staff
             else "Заявка отправлена, ожидайте подтверждения диспетчера")
    if ok and not staff:
        return redirect(url_for("my_bookings"))
    return redirect(url_for("trip_detail", trip_id=trip_id))


# ---------- бронирования ----------

@app.route("/my")
@login_required
def my_bookings():
    if g.user.is_staff:                      # у персонала своих бронирований нет
        return redirect(url_for("trips"))
    _, rows = q("SELECT * FROM fn_user_bookings(:u)", u=g.user.user_id)
    return render_template("my.html", rows=rows)


@app.post("/bookings/<int:pid>/cancel")
@login_required
def booking_cancel(pid):
    p = Session.get(Passenger, pid)
    if p is None:
        abort(404)
    if p.user_id != g.user.user_id and not g.user.is_staff:
        abort(403)
    trip_id, by_staff = p.trip_id, g.user.is_staff
    run(lambda: Session.execute(text("CALL set_booking_status(:p, :s, :staff)"),
                                dict(p=pid, s=STATUS_CANCELLED, staff=by_staff)),
        "Бронирование отменено")
    default = url_for("trip_detail", trip_id=trip_id) if by_staff else url_for("my_bookings")
    return redirect(safe_back(default))


@app.post("/bookings/<int:pid>/confirm")
@staff_required
def booking_confirm(pid):
    p = Session.get(Passenger, pid)
    if p is None:
        abort(404)
    trip_id = p.trip_id
    run(lambda: Session.execute(text("CALL set_booking_status(:p, :s, FALSE)"),
                                dict(p=pid, s=STATUS_CONFIRMED)), "Бронирование подтверждено")
    return redirect(safe_back(url_for("trip_detail", trip_id=trip_id)))


@app.post("/bookings/<int:pid>/delete")
@staff_required
def booking_delete(pid):
    p = Session.get(Passenger, pid)
    if p is None:
        abort(404)
    trip_id = p.trip_id
    run(lambda: Session.delete(p), "Запись удалена")
    return redirect(url_for("trip_detail", trip_id=trip_id))


@app.post("/bookings/<int:pid>/dismiss")
@login_required
def notice_dismiss(pid):
    p = Session.get(Passenger, pid)
    if p is None or p.user_id != g.user.user_id:
        abort(403)
    run(lambda: setattr(p, "notice_pending", False))
    return redirect(url_for("trips"))


# ---------- отчёты (только администратор) ----------

def parse_period():
    """Обязательный корректный период отчёта; None, если данные неверны."""
    d_from, d_to = arg("from"), arg("to")
    if not d_from or not d_to:
        flash("Укажите даты начала и конца периода для расчёта отчёта", "error")
        return None
    try:
        a, b = date.fromisoformat(d_from), date.fromisoformat(d_to)
    except ValueError:
        flash("Укажите корректные даты периода", "error")
        return None
    if b < a:
        flash("Дата конца периода не может быть раньше даты начала", "error")
        return None
    return a, b


def build_report(a, b):
    """Данные отчёта за период [a, b] включительно."""
    params = dict(f=a.isoformat(), t=(b + timedelta(days=1)).isoformat())
    window = "CAST(:f AS timestamp), CAST(:t AS timestamp)"
    return dict(
        drivers=q(f"SELECT * FROM fn_driver_load({window})", **params)[1],
        cars=q(f"SELECT * FROM fn_car_load({window})", **params)[1],
        routes=q(f"SELECT * FROM fn_route_demand({window})", **params)[1])


@app.route("/reports")
@admin_required
def reports_page():
    d_from, d_to = arg("from") or "", arg("to") or ""
    data = charts = tables = None
    if "from" in request.args or "to" in request.args:   # форма отправлена
        period = parse_period()
        if period:
            import reports                                 # matplotlib подгружается только здесь
            data = build_report(*period)
            charts = {k: base64.b64encode(v).decode() for k, v in reports.make_charts(data).items()}
            tables = dict(
                drivers=[(r["driver"], r["trips"], r["passengers"]) for r in data["drivers"]],
                cars=[(r["plate"], r["car"], r["trips"], r["passengers"]) for r in data["cars"]],
                routes=[(r["route_name"], r["trips"], r["passengers"], r["avg_passengers"])
                        for r in data["routes"]])
    return render_template("reports.html", d_from=d_from, d_to=d_to, data=data,
                           charts=charts, tables=tables)


@app.route("/reports/pdf")
@admin_required
def report_pdf():
    period = parse_period()
    if not period:
        return redirect(url_for("reports_page"))
    import reports
    a, b = period
    pdf = reports.build_pdf(a, b, build_report(a, b))
    return Response(pdf, mimetype="application/pdf", headers={
        "Content-Disposition": f'attachment; filename="report_{a.isoformat()}_{b.isoformat()}.pdf"'})


if __name__ == "__main__":
    app.run(host="127.0.0.1", port=int(os.getenv("PORT", "8000")), debug=True)
