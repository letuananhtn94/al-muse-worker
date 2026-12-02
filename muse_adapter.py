"""
Adapter Muse thực tế cho Worker (MUSE_ADAPTER_MODULE=muse_adapter).

Cung cấp execute(task, lost_event, delegate) theo MUSE_PROMPT.md mới:
- Thực thi thật qua runtime Muse, không chạy prompt như shell,
  không tự sinh kết quả giả.
- Kiểm tra lost_event và dừng an toàn khi mất lease.
- delegate là None với worker thường; chỉ có khi worker có role lead.

Cách thực thi:
  execute() ghi task nguyên vẹn vào state/queue/<job_id>.json,
  rồi chờ kết quả thật từ runtime Muse (agent / subagent, được cron
  giám sát gọi định kỳ) trong state/results/<job_id>.result.json:
    {"job_id": "...", "status": "ok"|"error", "result": "...", "error": "..."}
  Nếu lost_event được đặt (mất lease / task heartbeat thất bại),
  execute() dừng chờ và raise RuntimeError, worker sẽ không báo complete.
  Nếu có kết quả lỗi, execute() raise RuntimeError với lỗi đó,
  worker báo fail + retry.

  Delegation (Lead): nếu task có trường "subtasks" là danh sách
  [{"role": ..., "prompt": ..., "target_worker_id": ...}],
  execute() gọi delegate() cho từng subtask (delegate tự gắn
  assigned_by = Worker ID và parent_job_id = task hiện tại, do
  worker cung cấp), rồi theo dõi kết quả các task con qua Hub
  MCP list_tasks, tổng hợp và trả về kết quả đã tổng hợp.
  Không báo hoàn thành task cha trước khi có kết quả con (nếu cần).
"""
import json
import os
import time
from datetime import datetime, timezone
from pathlib import Path

BASE = Path(__file__).resolve().parent
STATE = BASE / "state"
QUEUE = STATE / "queue"
RESULTS = STATE / "results"


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def _hub_client():
    # Dùng chung client có proxy/CA của worker để gọi Hub.
    import importlib.util

    spec = importlib.util.spec_from_file_location("_mw", str(BASE / "muse_worker.py"))
    mw = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mw)
    cfg = mw.load_config()
    return mw, cfg


def _wait_result(job_id: str, lost_event) -> dict:
    RESULTS.mkdir(parents=True, exist_ok=True)
    result_path = RESULTS / f"{job_id}.result.json"
    while True:
        if lost_event is not None and lost_event.is_set():
            raise RuntimeError("lease lost while waiting for Muse runtime result")
        if result_path.exists():
            try:
                return json.loads(result_path.read_text(encoding="utf-8"))
            except Exception as e:
                raise RuntimeError(f"result file unreadable: {e}")
        time.sleep(2.0)


def _wait_child(child_job_id: str, lost_event, timeout_seconds: int = 300) -> dict:
    mw, cfg = _hub_client()
    deadline = time.time() + timeout_seconds
    while time.time() < deadline:
        if lost_event is not None and lost_event.is_set():
            raise RuntimeError("lease lost while waiting for child task")
        if True:
            for t in mw.tool(cfg,"list_tasks",{"limit":100}).get("tasks", []):
                if str(t.get("job_id")) == child_job_id:
                    if t.get("status") == "completed":
                        return {"status": "ok", "result": t.get("result") or ""}
                    if t.get("status") == "failed":
                        return {"status": "error", "error": t.get("error") or "child task failed"}
        time.sleep(5.0)
    raise RuntimeError(f"child task {child_job_id} did not complete in {timeout_seconds}s")


def execute(task: dict, lost_event, delegate=None) -> str:
    job_id = str(task["job_id"])
    QUEUE.mkdir(parents=True, exist_ok=True)
    RESULTS.mkdir(parents=True, exist_ok=True)
    mw,cfg=_hub_client()
    task=dict(task)
    task["attachments"]=mw.tool(cfg,"list_files",{"job_id":job_id,"limit":100})["files"]
    # Ghi task nguyên vẹn, kèm người giao / task cha / worker đích nếu có.
    (QUEUE / f"{job_id}.json").write_text(
        json.dumps(task, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    subtasks = task.get("subtasks") or []
    if subtasks:
        if delegate is None:
            raise RuntimeError("delegate requires lead role")
        child_ids = []
        for sub in subtasks:
            if lost_event is not None and lost_event.is_set():
                raise RuntimeError("lease lost before delegating")
            created = delegate(
                sub.get("role", "general"),
                sub.get("prompt", ""),
                sub.get("target_worker_id"),
            )
            # delegate() trả về JSON Hub; job_id nằm ở nhiều dạng khác nhau.
            child_id = None
            if isinstance(created, dict):
                child_id = (
                    created.get("job_id")
                    or (created.get("task") or {}).get("job_id")
                    or created.get("id")
                )
            if not child_id:
                raise RuntimeError(f"delegate did not return a child job_id: {str(created)[:200]}")
            child_ids.append(str(child_id))
        # Theo dõi và tổng hợp kết quả con; không hoàn thành cha trước.
        parts = []
        for child_id in child_ids:
            child = _wait_child(child_id, lost_event)
            if child.get("status") != "ok":
                raise RuntimeError(f"child {child_id} failed: {child.get('error')}")
            parts.append(f"[{child_id}] {child.get('result')}")
        # Ghi kết quả tổng hợp để runtime cũng thấy, rồi trả về.
        aggregated = "Tổng hợp kết quả task con:\n" + "\n".join(parts)
        (RESULTS / f"{job_id}.result.json").write_text(
            json.dumps({"job_id": job_id, "status": "ok", "result": aggregated}, ensure_ascii=False),
            encoding="utf-8",
        )
        return aggregated
    result = _wait_result(job_id, lost_event)
    if result.get("status") == "ok":
        from hub_mcp_client import upload
        ids=[]
        with mw._make_client(120.0) as client:
            for path in result.get("output_files",[]):
                if lost_event.is_set(): raise RuntimeError("lease lost")
                p=Path(path).resolve()
                allowed=(STATE/"artifacts"/job_id).resolve()
                if not p.is_relative_to(allowed) or not p.is_file(): raise ValueError("Output outside task artifact directory")
                ids.append(upload(client,cfg,p,job_id)["file_id"])
        return str(result.get("result", "")) + ("\nFile IDs: "+", ".join(ids) if ids else "")
    raise RuntimeError(str(result.get("error", "executor error"))[:500])
