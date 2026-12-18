"""Слой доступа к PostgreSQL для АИС «Междугородние перевозки маршрутным такси»."""
import psycopg2


class DbError(Exception):
    """Ошибка БД с читаемым сообщением (в том числе из триггеров и процедур)."""


class Database:
    def __init__(self):
        self.conn = None

    def connect(self, host, port, dbname, user, password):
        self.conn = psycopg2.connect(
            host=host, port=port, dbname=dbname, user=user, password=password
        )

    def query(self, sql, params=None):
        """SELECT / функции, возвращающие набор строк. Результат: (колонки, строки)."""
        return self._run(sql, params, fetch=True)

    def execute(self, sql, params=None):
        """INSERT / UPDATE / DELETE / CALL."""
        self._run(sql, params, fetch=False)

    def _run(self, sql, params, fetch):
        try:
            with self.conn.cursor() as cur:
                cur.execute(sql, params)
                result = None
                if fetch:
                    result = ([d[0] for d in cur.description], cur.fetchall())
            self.conn.commit()
            return result
        except psycopg2.Error as e:
            self.conn.rollback()
            msg = getattr(getattr(e, "diag", None), "message_primary", None) or str(e)
            raise DbError(msg) from e
