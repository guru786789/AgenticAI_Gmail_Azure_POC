from datetime import UTC, datetime

import pytest
from azure.core.exceptions import ResourceExistsError, ResourceModifiedError, ResourceNotFoundError
from azure.data.tables import TableEntity

from agents.storage import WorkflowStore


class FakeTable:
    """Just enough of TableClient, including its optimistic concurrency."""

    def __init__(self):
        self.rows, self.version, self.before_update = {}, 0, None

    def create_entity(self, entity):
        if entity["RowKey"] in self.rows:
            raise ResourceExistsError()
        self._write(entity)

    def _write(self, entity):
        self.version += 1
        self.rows[entity["RowKey"]] = ({**self.rows.get(entity["RowKey"], ({},))[0], **entity}, self.version)

    def get_entity(self, partition, row_key):
        if row_key not in self.rows:
            raise ResourceNotFoundError()
        data, version = self.rows[row_key]
        entity = TableEntity(data)
        entity._metadata = {"etag": version, "timestamp": datetime.now(UTC)}
        return entity

    def update_entity(self, entity, mode, etag, match_condition):
        if self.before_update:
            self.before_update()
        if self.rows[entity["RowKey"]][1] != etag:
            raise ResourceModifiedError()
        self._write(entity)

    def upsert_entity(self, entity, mode):
        self._write(entity)


@pytest.fixture
def table():
    return FakeTable()


def test_begin_records_a_message_once(table):
    store = WorkflowStore(table, FakeTable())
    assert store.begin("a") == "received"
    store.mark_queued("a")
    assert store.begin("a") == "queued"


def test_mark_queued_never_overwrites_a_finished_request(table):
    store = WorkflowStore(table, FakeTable())
    store.begin("a")
    table.before_update = lambda: store.set_status("a", "completed")
    store.mark_queued("a")
    assert store.status("a") == "completed"
