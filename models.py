"""ORM-модели SQLAlchemy 2.0 и подключение к PostgreSQL (драйвер psycopg2).

Структура таблиц создаётся скриптом schema.sql, здесь она только описана классами.
Параметры подключения берутся из переменных окружения PGHOST, PGPORT,
PGDATABASE, PGUSER, PGPASSWORD.
"""
import os
from datetime import datetime
from decimal import Decimal
from typing import List, Optional

from sqlalchemy import (Boolean, DateTime, ForeignKey, Numeric, String, create_engine, func)
from sqlalchemy.engine import URL
from sqlalchemy.orm import (DeclarativeBase, Mapped, mapped_column, relationship,
                            scoped_session, sessionmaker)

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


class Car(Base):
    __tablename__ = "car"

    plate: Mapped[str] = mapped_column(String(12), primary_key=True)
    brand: Mapped[str] = mapped_column(String(40))
    model: Mapped[str] = mapped_column(String(40))
    seats: Mapped[int]


class Driver(Base):
    __tablename__ = "driver"

    driver_id: Mapped[int] = mapped_column(primary_key=True)
    full_name: Mapped[str] = mapped_column(String(100))
    phone: Mapped[str] = mapped_column(String(20))


class Route(Base):
    """Направление: пункт отправления, пункт назначения и стоимость одного места."""
    __tablename__ = "route"

    route_id: Mapped[int] = mapped_column(primary_key=True)
    origin: Mapped[str] = mapped_column(String(60))
    destination: Mapped[str] = mapped_column(String(60))
    price: Mapped[Decimal] = mapped_column(Numeric(10, 2))

    @property
    def name(self) -> str:
        return f"{self.origin} — {self.destination}"


class BookingStatus(Base):
    __tablename__ = "booking_status"

    status_id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(40), unique=True)
    occupies_seat: Mapped[bool] = mapped_column(Boolean)


class User(Base):
    __tablename__ = "users"

    user_id: Mapped[int] = mapped_column(primary_key=True)
    email: Mapped[str] = mapped_column(String(120), unique=True)
    password_hash: Mapped[str] = mapped_column(String(255))
    role: Mapped[str] = mapped_column(String(12), server_default="passenger")

    @property
    def is_admin(self) -> bool:
        return self.role == "admin"

    @property
    def is_dispatcher(self) -> bool:
        return self.role == "dispatcher"

    @property
    def is_staff(self) -> bool:
        """Администратор или диспетчер."""
        return self.role in ("admin", "dispatcher")


class Trip(Base):
    __tablename__ = "trip"

    trip_id: Mapped[int] = mapped_column(primary_key=True)
    route_id: Mapped[int] = mapped_column(ForeignKey("route.route_id"))
    plate: Mapped[str] = mapped_column(ForeignKey("car.plate"))
    driver_id: Mapped[int] = mapped_column(ForeignKey("driver.driver_id"))
    departure_time: Mapped[datetime] = mapped_column(DateTime)
    price: Mapped[Decimal] = mapped_column(Numeric(10, 2), server_default="0")
    passengers_count: Mapped[int] = mapped_column(server_default="0")

    route: Mapped[Route] = relationship()
    car: Mapped[Car] = relationship()
    driver: Mapped[Driver] = relationship()
    # Каскадное удаление выполняет СУБД (ON DELETE CASCADE)
    bookings: Mapped[List["Passenger"]] = relationship(
        back_populates="trip", passive_deletes=True)


class Passenger(Base):
    __tablename__ = "passenger"

    passenger_id: Mapped[int] = mapped_column(primary_key=True)
    trip_id: Mapped[int] = mapped_column(ForeignKey("trip.trip_id"))
    user_id: Mapped[Optional[int]] = mapped_column(ForeignKey("users.user_id"))
    status_id: Mapped[int] = mapped_column(ForeignKey("booking_status.status_id"),
                                           server_default="1")
    address: Mapped[str] = mapped_column(String(200))
    pax_count: Mapped[int]
    phone: Mapped[Optional[str]] = mapped_column(String(20))
    created_at: Mapped[datetime] = mapped_column(DateTime, server_default=func.now())
    notice_pending: Mapped[bool] = mapped_column(Boolean, server_default="false")

    trip: Mapped[Trip] = relationship(back_populates="bookings")
