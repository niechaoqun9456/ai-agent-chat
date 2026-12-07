"""SQLite 会话持久化测试：多会话隔离、跨实例重启恢复、工具消息完整性与级联删除。"""

from __future__ import annotations

from pathlib import Path

from app.storage.sqlite_store import SQLiteSessionStore


def test_multi_session_isolation_and_restart_persistence(tmp_path: Path) -> None:
    db_file = tmp_path / "nested" / "chat.db"
    store = SQLiteSessionStore(db_file)

    s1 = store.create_session(title="天气查询")
    s2 = store.create_session(title="数学计算")

    tool_calls = [
        {
            "id": "call_1",
            "type": "function",
            "function": {"name": "get_weather", "arguments": '{"city": "上海"}'},
        }
    ]
    store.append_message(s1.id, role="user", content="上海天气？")
    store.append_message(s1.id, role="assistant", content="", tool_calls=tool_calls)
    store.append_message(
        s1.id,
        role="tool",
        content='{"city": "上海", "temperature": 14}',
        tool_call_id="call_1",
        name="get_weather",
    )
    store.append_message(s1.id, role="assistant", content="上海当前 14°C。")
    store.append_message(s2.id, role="user", content="1+1=?")

    # 模拟服务重启：重新打开同一个 SQLite 文件
    reopened = SQLiteSessionStore(db_file)

    sessions = reopened.list_sessions()
    assert len(sessions) == 2
    assert {s.id for s in sessions} == {s1.id, s2.id}

    s1_messages = reopened.get_messages(s1.id)
    s2_messages = reopened.get_messages(s2.id)
    assert len(s1_messages) == 4
    assert len(s2_messages) == 1

    # 验证还原给 OpenAI SDK 的结构完整保留了 tool_calls 和 tool_call_id
    openai_msgs = [m.to_openai_message() for m in s1_messages]
    assert openai_msgs[1]["tool_calls"] == tool_calls
    assert openai_msgs[2]["role"] == "tool"
    assert openai_msgs[2]["tool_call_id"] == "call_1"
    assert openai_msgs[2]["name"] == "get_weather"


def test_delete_session_cascades_messages(tmp_path: Path) -> None:
    store = SQLiteSessionStore(tmp_path / "cascade.db")
    session = store.create_session()
    store.append_message(session.id, role="user", content="第一句")
    store.update_title_if_default(session.id, "第一句")

    updated = store.get_session(session.id)
    assert updated is not None
    assert updated.title == "第一句"

    assert store.delete_session(session.id) is True
    assert store.get_session(session.id) is None
    assert store.get_messages(session.id) == []
