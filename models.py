"""ORM-модели SQLAlchemy 2.0 и подключение к PostgreSQL (драйвер psycopg2).

Структура таблиц создаётся скриптом schema_v2.sql, здесь она только описана классами.
Параметры подключения берутся из переменных окружения PGHOST, PGPORT,
PGDATABASE, PGUSER, PGPASSWORD.
"""
import os
from datetime import datetime
from typing import List, Optional

from sqlalchemy import (
    Boolean,
    DateTime,
    Float,
    ForeignKey,
    String,
    UniqueConstraint,
    create_engine,
    func,
)
from sqlalchemy.engine import URL
from sqlalchemy.orm import (
    DeclarativeBase,
    Mapped,
    mapped_column,
    relationship,
    scoped_session,
    sessionmaker,
)

engine = create_engine(
    URL.create(
        "postgresql+psycopg2",
        username=os.getenv("PGUSER", "postgres"),
        password=os.getenv("PGPASSWORD", ""),
        host=os.getenv("PGHOST", "localhost"),
        port=int(os.getenv("PGPORT", "5432")),
        database=os.getenv("PGDATABASE", "taxi"),
    ),
    pool_pre_ping=True,
)
Session = scoped_session(sessionmaker(bind=engine))


class Base(DeclarativeBase):
    pass


# --- Справочники адресов ---

class SettlementType(Base):
    __tablename__ = "settlement_types"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(64), unique=True)
    short_name: Mapped[Optional[str]] = mapped_column(String(16))


class Settlement(Base):
    __tablename__ = "settlements"
    __table_args__ = (UniqueConstraint("name", "settlement_type_id"),)

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(128))
    short_name: Mapped[Optional[str]] = mapped_column(String(32))
    settlement_type_id: Mapped[int] = mapped_column(ForeignKey("settlement_types.id"))

    settlement_type: Mapped[SettlementType] = relationship()


class StreetType(Base):
    __tablename__ = "street_types"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(64), unique=True)
    short_name: Mapped[Optional[str]] = mapped_column(String(16))


class Street(Base):
    __tablename__ = "streets"
    __table_args__ = (UniqueConstraint("name", "street_type_id"),)

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(128))
    short_name: Mapped[Optional[str]] = mapped_column(String(32))
    street_type_id: Mapped[int] = mapped_column(ForeignKey("street_types.id"))

    street_type: Mapped[StreetType] = relationship()


class Address(Base):
    __tablename__ = "addresses"

    id: Mapped[int] = mapped_column(primary_key=True)
    house: Mapped[str] = mapped_column(String(16))
    apartment: Mapped[Optional[str]] = mapped_column(String(16))
    short_name: Mapped[Optional[str]] = mapped_column(String(64))
    settlement_id: Mapped[int] = mapped_column(ForeignKey("settlements.id"))
    street_id: Mapped[int] = mapped_column(ForeignKey("streets.id"))

    settlement: Mapped[Settlement] = relationship()
    street: Mapped[Street] = relationship()


# --- Справочники транспорта ---

class Brand(Base):
    __tablename__ = "brands"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(64), unique=True)
    short_name: Mapped[Optional[str]] = mapped_column(String(16))


class Model(Base):
    __tablename__ = "models"
    __table_args__ = (UniqueConstraint("name", "brand_id"),)

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(64))
    short_name: Mapped[Optional[str]] = mapped_column(String(16))
    brand_id: Mapped[int] = mapped_column(ForeignKey("brands.id"))

    brand: Mapped[Brand] = relationship()


class Car(Base):
    __tablename__ = "cars"

    plate: Mapped[str] = mapped_column(String(16), primary_key=True)
    seats: Mapped[int]
    brand_id: Mapped[int] = mapped_column(ForeignKey("brands.id"))
    model_id: Mapped[int] = mapped_column(ForeignKey("models.id"))

    brand: Mapped[Brand] = relationship()
    model: Mapped[Model] = relationship()


# --- Справочники телефонов и водителей ---

class PhoneType(Base):
    __tablename__ = "phone_types"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(64), unique=True)
    short_name: Mapped[Optional[str]] = mapped_column(String(16))


class Phone(Base):
    __tablename__ = "phones"

    id: Mapped[int] = mapped_column(primary_key=True)
    phone_number: Mapped[str] = mapped_column(String(20))
    phone_type_id: Mapped[int] = mapped_column(ForeignKey("phone_types.id"))

    phone_type: Mapped[PhoneType] = relationship()


class Driver(Base):
    __tablename__ = "drivers"

    id: Mapped[int] = mapped_column(primary_key=True)
    last_name: Mapped[str] = mapped_column(String(64))
    first_name: Mapped[str] = mapped_column(String(64))
    middle_name: Mapped[Optional[str]] = mapped_column(String(64))
    phone_id: Mapped[Optional[int]] = mapped_column(ForeignKey("phones.id"))

    phone: Mapped[Optional[Phone]] = relationship()

    @property
    def full_name(self) -> str:
        parts = [self.last_name, self.first_name]
        if self.middle_name:
            parts.append(self.middle_name)
        return " ".join(parts)


# --- Маршруты, статусы бронирования и пользователи ---

class Route(Base):
    __tablename__ = "routes"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(128), unique=True)
    short_name: Mapped[Optional[str]] = mapped_column(String(32))


class BookingStatus(Base):
    __tablename__ = "booking_statuses"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(64), unique=True)
    occupies_seat: Mapped[bool] = mapped_column(Boolean)
    short_name: Mapped[Optional[str]] = mapped_column(String(16))


class User(Base):
    __tablename__ = "users"

    id: Mapped[int] = mapped_column(primary_key=True)
    is_admin: Mapped[bool] = mapped_column(Boolean, server_default="false")
    role: Mapped[str] = mapped_column(String(16), server_default="passenger")
    email: Mapped[str] = mapped_column(String(120), unique=True)
    password_hash: Mapped[str] = mapped_column(String(256))

    @property
    def is_dispatcher(self) -> bool:
        return self.role == "dispatcher"

    @property
    def is_staff(self) -> bool:
        """Администратор или диспетчер."""
        return self.is_admin or self.role in ("admin", "dispatcher")


# --- Транзакционное ядро ---

class Trip(Base):
    __tablename__ = "trips"

    id: Mapped[int] = mapped_column(primary_key=True)
    departure_time: Mapped[datetime] = mapped_column(DateTime)
    price: Mapped[float] = mapped_column(Float, server_default="0")
    passengers_count: Mapped[int] = mapped_column(server_default="0")
    route_id: Mapped[int] = mapped_column(ForeignKey("routes.id"))
    car_plate: Mapped[str] = mapped_column(ForeignKey("cars.plate"))
    driver_id: Mapped[int] = mapped_column(ForeignKey("drivers.id"))

    route: Mapped[Route] = relationship()
    car: Mapped[Car] = relationship()
    driver: Mapped[Driver] = relationship()
    bookings: Mapped[List["Passenger"]] = relationship(
        back_populates="trip", passive_deletes=True
    )


class Passenger(Base):
    __tablename__ = "passengers"

    id: Mapped[int] = mapped_column(primary_key=True)
    pax_count: Mapped[int]
    created_at: Mapped[datetime] = mapped_column(DateTime, server_default=func.now())
    trip_id: Mapped[int] = mapped_column(ForeignKey("trips.id"))
    status_id: Mapped[int] = mapped_column(
        ForeignKey("booking_statuses.id"), server_default="1"
    )
    address_id: Mapped[int] = mapped_column(ForeignKey("addresses.id"))
    user_id: Mapped[Optional[int]] = mapped_column(ForeignKey("users.id"))
    phone_id: Mapped[Optional[int]] = mapped_column(ForeignKey("phones.id"))

    trip: Mapped[Trip] = relationship(back_populates="bookings")
    status: Mapped[BookingStatus] = relationship()
    address: Mapped[Address] = relationship()
    user: Mapped[Optional[User]] = relationship()
    phone: Mapped[Optional[Phone]] = relationship()
