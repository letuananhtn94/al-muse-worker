"""
Muse Worker v2 — nâng cấp từ repo letuananhtn94/al-muse-worker, commit 6b803f26.
File gốc mới được giữ tại muse_worker.upstream-v2.py.
Cấu hình hiện tại được giữ nguyên: Hub, Worker ID, roles lấy từ worker.env
(không ghi đè). Thêm so với v1:
- Presence độc lập mỗi 30 giây: POST /api/workers/heartbeat (Hub đánh dấu
  Offline sau 120 giây), chạy trên thread riêng, không phụ thuộc task.
- Task heartbeat gia hạn lease riêng: POST /api/tasks/<job_id>/heartbeat
  mỗi min(60, lease/3) giây; thất bại -> đặt lost_event, dừng an toàn.
- Adapter thật qua MUSE_ADAPTER_MODULE (muse_adapter.execute):
  execute(task, lost_event, delegate). Không có adapter -> từ chối khởi động.
- Delegate Lead: chỉ khi "lead" trong roles. delegate(role, prompt,
  target_worker_id=None) POST /api/tasks, tự gắn assigned_by = Worker ID
  và parent_job_id = task hiện tại. Worker thường nhận delegate=None.
- Giao task theo role / muse id: task có target_worker_id thì CHỈ worker
  đó được nhận; task có role thì chỉ worker có role đó được nhận. Worker
  kiểm tra lại sau khi claim (phòng khi Hub không lọc): không khớp thì
  trả task về Hub (/fail, retry=True) và không thực thi, không báo complete.
- Sửa lỗi v1: status.json trước đây merge giá trị cũ đè lên worker_id /
  hub_url mới; nay các trường cấu hình luôn lấy từ cfg hiện tại.
- Không chạy prompt như shell, không báo complete khi chưa có kết quả thật.
- File lock chống trùng, tôn trọng Stop (desired_state / SIGTERM).
"""
import fcntl
import importlib
import json
import os
import signal
import sys
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

import httpx

BASE = Path(__file__).resolve().parent
STATE = BASE / "state"
QUEUE = STATE / "queue"
RESULTS = STATE / "results"
LOG_FILE = STATE / "worker.log"
STATUS_FILE = STATE / "status.json"
DESIRED_FILE = STATE / "desired_state.txt"
LOCK_FILE = STATE / "worker.lock"
PID_FILE = STATE / "worker.pid"
PRESENCE_SECONDS = 30
ALLOWED_ROLES = {"lead", "general", "coder", "researcher", "tester", "devops", "designer"}
CONFIG_KEYS = ("worker_id", "hub_url", "roles", "lease_seconds", "heartbeat_seconds", "polling_seconds", "adapter_module")


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def log(msg: str) -> None:
    line = f"{_now_iso()} {msg}\n"
    try:
        STATE.mkdir(parents=True, exist_ok=True)
        with open(LOG_FILE, "a", encoding="utf-8") as f:
            f.write(line)
    except Exception:
        pass
    print(line, end="", flush=True)


def load_env_file(path: Path) -> dict:
    values = {}
    if not path.exists():
        return values
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        values[key.strip()] = val.strip().strip('"').strip("'")
    return values


def load_config() -> dict:
    env = load_env_file(BASE / "worker.env")

    def get(key: str, default: str) -> str:
        return os.getenv(key, env.get(key, default)).strip()

    hub_url = get("MUSE_HUB_URL", "https://hub.example.com").rstrip("/")
    worker_id = get("MUSE_WORKER_ID", "muse-vm-01")
    roles = [r.strip() for r in get("MUSE_ROLES", "general").split(",") if r.strip()]
    try:
        lease = int(get("MUSE_LEASE_SECONDS", "300"))
    except ValueError:
        lease = 300
    try:
        heartbeat = int(get("MUSE_HEARTBEAT_SECONDS", "60"))
    except ValueError:
        heartbeat = 60
    try:
        polling = int(get("MUSE_POLLING_SECONDS", "5"))
    except ValueError:
        polling = 5
    adapter_module = get("MUSE_ADAPTER_MODULE", "")
    errors = []
    if not hub_url.startswith(("http://", "https://")):
        errors.append("MUSE_HUB_URL phải bắt đầu bằng http:// hoặc https://")
    if not worker_id or len(worker_id) > 64 or any(c not in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_" for c in worker_id):
        errors.append("MUSE_WORKER_ID chỉ gồm chữ, số, - và _, tối đa 64 ký tự")
    if not roles or not set(roles).issubset(ALLOWED_ROLES):
        errors.append(f"MUSE_ROLES chỉ gồm: {', '.join(sorted(ALLOWED_ROLES))}")
    if not 60 <= lease <= 3600:
        errors.append("MUSE_LEASE_SECONDS phải từ 60 đến 3600 (theo worker mới của repo)")
    if not 10 <= heartbeat <= 300:
        errors.append("MUSE_HEARTBEAT_SECONDS phải từ 10 đến 300")
    if not 1 <= polling <= 60:
        errors.append("MUSE_POLLING_SECONDS phải từ 1 đến 60")
    if heartbeat >= lease:
        errors.append("MUSE_HEARTBEAT_SECONDS phải nhỏ hơn MUSE_LEASE_SECONDS")
    if errors:
        raise ValueError("; ".join(errors))
    return {
        "hub_url": hub_url,
        "worker_id": worker_id,
        "roles": roles,
        "lease_seconds": lease,
        "heartbeat_seconds": heartbeat,
        "polling_seconds": polling,
        "adapter_module": adapter_module,
    }


def _make_client(timeout: float = 15.0):
    """httpx qua egress proxy của nền tảng; proxy/CA đọc từ env lúc chạy."""
    proxy = os.getenv("https_proxy") or os.getenv("HTTPS_PROXY") or os.getenv("http_proxy") or os.getenv("HTTP_PROXY")
    ca = os.getenv("SSL_CERT_FILE") or "/run/hatch/egress-tls/ca-bundle.pem"
    verify = ca if ca and os.path.exists(ca) else True
    if proxy:
        return httpx.Client(timeout=timeout, trust_env=False, proxy=proxy, verify=verify)
    return httpx.Client(timeout=timeout, trust_env=False, verify=verify)


def write_status(cfg: dict, **extra) -> None:
    STATE.mkdir(parents=True, exist_ok=True)
    status = {
        "worker_id": cfg["worker_id"],
        "hub_url": cfg["hub_url"],
        "roles": cfg["roles"],
        "lease_seconds": cfg["lease_seconds"],
        "heartbeat_seconds": cfg["heartbeat_seconds"],
        "polling_seconds": cfg["polling_seconds"],
        "adapter_module": cfg.get("adapter_module", ""),
        "presence_seconds": PRESENCE_SECONDS,
        "updated_at": _now_iso(),
        "hub_reachable": False,
        "last_connection_at": None,
        "last_heartbeat_at": None,
        "last_presence_at": None,
        "presence_ok": 0,
        "presence_error": None,
        "state": "starting",
        "current_task": None,
        "last_error": None,
    }
    if STATUS_FILE.exists():
        try:
            old = json.loads(STATUS_FILE.read_text(encoding="utf-8"))
            # Chỉ giữ các trường trạng thái cũ, KHÔNG đè trường cấu hình.
            for k in ("hub_reachable", "last_connection_at", "last_heartbeat_at", "last_presence_at", "presence_ok", "presence_error", "state", "current_task", "last_error"):
                if k in old and k not in extra:
                    status[k] = old[k]
        except Exception:
            pass
    status["updated_at"] = _now_iso()
    status.update(extra)
    STATUS_FILE.write_text(json.dumps(status, ensure_ascii=False, indent=2), encoding="utf-8")


def desired_state() -> str:
    try:
        return DESIRED_FILE.read_text(encoding="utf-8").strip().lower()
    except Exception:
        return "running"


def post(cfg: dict, path: str, payload: dict):
    with _make_client(15.0) as client:
        resp = client.post(f"{cfg['hub_url']}{path}", json=payload)
        resp.raise_for_status()
        return resp.json()


def check_hub(cfg: dict) -> dict:
    try:
        with _make_client(10.0) as client:
            resp = client.get(f"{cfg['hub_url']}/health")
            return {"reachable": resp.status_code < 500, "http_status": resp.status_code, "checked_at": _now_iso()}
    except Exception as e:
        return {"reachable": False, "http_status": None, "error": str(e)[:300], "checked_at": _now_iso()}


def _valid_worker_id(value) -> bool:
    return bool(value) and len(str(value)) <= 64 and all(
        c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"
        for c in str(value)
    )


def delegate_task(cfg: dict, role: str, prompt: str, parent_job_id: str, target_worker_id=None):
    if "lead" not in cfg["roles"]:
        raise PermissionError("Lead role required locally")
    if role not in ALLOWED_ROLES:
        raise ValueError(f"role đích không hợp lệ: {role}")
    if target_worker_id:
        if not _valid_worker_id(target_worker_id):
            raise ValueError(f"target_worker_id không hợp lệ: {target_worker_id}")
        if str(target_worker_id) == cfg["worker_id"]:
            raise ValueError("không tự giao task cho chính mình")
    return post(cfg, "/api/tasks", {
        "role": role,
        "prompt": prompt,
        "assigned_by": cfg["worker_id"],
        "parent_job_id": parent_job_id,
        "target_worker_id": target_worker_id,
    })


def _assignment_mismatch(cfg: dict, task: dict):
    """Trả về lý do không khớp, hoặc None nếu worker này được nhận task.

    - target_worker_id có giá trị: chỉ đúng worker đó được nhận.
    - role: chỉ worker có role đó được nhận.
    """
    target = task.get("target_worker_id")
    if target and str(target) != cfg["worker_id"]:
        return f"task target_worker_id={target}, worker này là {cfg['worker_id']}"
    role = task.get("role")
    if role and role not in cfg["roles"]:
        return f"task role={role}, worker này có roles={','.join(cfg['roles'])}"
    return None


def presence_loop(cfg: dict, stop: threading.Event) -> None:
    while not stop.is_set():
        try:
            post(cfg, "/api/workers/heartbeat", {"worker_id": cfg["worker_id"], "roles": cfg["roles"]})
            write_status(cfg, last_presence_at=_now_iso(), presence_error=None)
            # Tăng đếm presence_ok một cách an toàn qua file status.
            try:
                s = json.loads(STATUS_FILE.read_text(encoding="utf-8"))
                write_status(cfg, presence_ok=int(s.get("presence_ok", 0)) + 1)
            except Exception:
                pass
        except Exception as e:
            log(f"[{cfg['worker_id']}] Presence failed: {e}")
            write_status(cfg, presence_error=str(e)[:200])
        stop.wait(PRESENCE_SECONDS)


def renew_loop(cfg: dict, job_id: str, stop: threading.Event, lost: threading.Event) -> None:
    interval = min(60, cfg["lease_seconds"] // 3)
    while not stop.wait(interval):
        try:
            post(cfg, f"/api/tasks/{job_id}/heartbeat", {"worker_id": cfg["worker_id"], "lease_seconds": cfg["lease_seconds"]})
            write_status(cfg, last_heartbeat_at=_now_iso())
        except Exception as e:
            log(f"[{cfg['worker_id']}] Task heartbeat failed for {job_id}: {e}")
            lost.set()
            return


STOP_REQUESTED = False


def _request_stop(signum, frame):
    global STOP_REQUESTED
    STOP_REQUESTED = True


def run_loop(cfg: dict, execute) -> int:
    QUEUE.mkdir(parents=True, exist_ok=True)
    RESULTS.mkdir(parents=True, exist_ok=True)
    write_status(cfg, state="running", last_heartbeat_at=_now_iso(), last_presence_at=_now_iso())
    log(f"[{cfg['worker_id']}] Worker v2 started. Hub={cfg['hub_url']} roles={','.join(cfg['roles'])} lease={cfg['lease_seconds']}s heartbeat={cfg['heartbeat_seconds']}s polling={cfg['polling_seconds']}s presence={PRESENCE_SECONDS}s adapter={cfg.get('adapter_module')}")
    shutdown = threading.Event()
    threading.Thread(target=presence_loop, args=(cfg, shutdown), daemon=True).start()
    idle_sleep = float(cfg["polling_seconds"])
    released_job_ids = set()
    try:
        with _make_client(15.0) as client:
            while True:
                if STOP_REQUESTED:
                    log(f"[{cfg['worker_id']}] Received stop signal, exiting gracefully.")
                    write_status(cfg, state="stopped")
                    return 0
                if desired_state() == "stopped":
                    log(f"[{cfg['worker_id']}] Stop requested, exiting gracefully.")
                    write_status(cfg, state="stopped")
                    return 0
                try:
                    resp = client.post(f"{cfg['hub_url']}/api/tasks/claim", json={"worker_id": cfg["worker_id"], "roles": cfg["roles"], "lease_seconds": cfg["lease_seconds"]})
                    resp.raise_for_status()
                    write_status(cfg, hub_reachable=True, last_connection_at=_now_iso(), last_error=None)
                    task = resp.json().get("task")
                    if not task:
                        time.sleep(idle_sleep)
                        idle_sleep = min(idle_sleep + 1.0, 10.0)
                        continue
                    idle_sleep = float(cfg["polling_seconds"])
                    job_id = str(task["job_id"])
                    # Giao task theo role / muse id: không khớp thì trả
                    # task về Hub, không thực thi, không báo complete.
                    mismatch = _assignment_mismatch(cfg, task)
                    if mismatch:
                        log(f"[{cfg['worker_id']}] Task {job_id} không dành cho worker này ({mismatch}); trả về Hub để worker đúng nhận.")
                        try:
                            client.post(f"{cfg['hub_url']}/api/tasks/{job_id}/fail", json={"worker_id": cfg["worker_id"], "error": "assignment mismatch: " + mismatch, "retry": True}).raise_for_status()
                        except Exception as e:
                            log(f"[{cfg['worker_id']}] Could not release mismatched task {job_id}: {e}")
                        # Tránh claim lại liên tục cùng một task khi Hub
                        # chưa lọc: chờ lâu hơn mỗi lần gặp lại.
                        released_job_ids.add(job_id)
                        time.sleep(30.0 if len(released_job_ids) < 10 else 60.0)
                        continue
                    lease_deadline = time.time() + cfg["lease_seconds"]
                    log(f"[{cfg['worker_id']}] Claimed task {job_id} (assigned_by={task.get('assigned_by')} parent={task.get('parent_job_id')} target={task.get('target_worker_id')}).")
                    write_status(cfg, state="running-task", current_task={
                        "job_id": job_id,
                        "role": task.get("role"),
                        "assigned_by": task.get("assigned_by"),
                        "parent_job_id": task.get("parent_job_id"),
                        "target_worker_id": task.get("target_worker_id"),
                        "claimed_at": _now_iso(),
                        "lease_deadline": datetime.fromtimestamp(lease_deadline, tz=timezone.utc).isoformat(),
                    })
                    stop, lost = threading.Event(), threading.Event()
                    renew = threading.Thread(target=renew_loop, args=(cfg, job_id, stop, lost), daemon=True)
                    renew.start()

                    def delegate(role, prompt, target_worker_id=None):
                        if lost.is_set() or stop.is_set():
                            raise RuntimeError("Task lease unavailable")
                        return delegate_task(cfg, role, prompt, job_id, target_worker_id)

                    try:
                        result = execute(task, lost, delegate if "lead" in cfg["roles"] else None)
                        if lost.is_set():
                            log(f"[{cfg['worker_id']}] Lease lost for {job_id}, not reporting complete.")
                            write_status(cfg, state="running", current_task=None, last_error="lease lost during execution")
                        else:
                            client.post(f"{cfg['hub_url']}/api/tasks/{job_id}/complete", json={"worker_id": cfg["worker_id"], "result": str(result)}).raise_for_status()
                            log(f"[{cfg['worker_id']}] Completed {job_id} with real result.")
                    except Exception as exc:
                        if not lost.is_set():
                            try:
                                client.post(f"{cfg['hub_url']}/api/tasks/{job_id}/fail", json={"worker_id": cfg["worker_id"], "error": type(exc).__name__ + ": " + str(exc)[:300], "retry": True}).raise_for_status()
                            except Exception as e:
                                log(f"[{cfg['worker_id']}] Could not report fail for {job_id}: {e}")
                        else:
                            log(f"[{cfg['worker_id']}] Task {job_id} failed after lease loss: {exc}")
                    finally:
                        stop.set()
                        renew.join(timeout=5)
                    write_status(cfg, state="running", current_task=None)
                except Exception as net_err:
                    log(f"[{cfg['worker_id']}] Hub chưa phản hồi: {net_err}")
                    write_status(cfg, hub_reachable=False, last_error=str(net_err)[:300])
                    time.sleep(5.0)
    finally:
        shutdown.set()


def main(argv: list[str]) -> int:
    STATE.mkdir(parents=True, exist_ok=True)
    if "--check-hub" in argv:
        try:
            cfg = load_config()
        except ValueError as e:
            print(json.dumps({"ok": False, "error": str(e)}, ensure_ascii=False))
            return 2
        result = {"ok": True, "check": check_hub(cfg)}
        try:
            presence = post(cfg, "/api/workers/heartbeat", {"worker_id": cfg["worker_id"], "roles": cfg["roles"]})
            result["presence"] = presence
        except Exception as e:
            result["presence_error"] = str(e)[:300]
        print(json.dumps(result, ensure_ascii=False))
        return 0
    try:
        cfg = load_config()
    except ValueError as e:
        log(f"Config invalid: {e}")
        return 2
    module = (cfg.get("adapter_module") or "").strip()
    if not module:
        log("Refusing to start: MUSE_ADAPTER_MODULE is not configured with a real Muse runtime adapter")
        return 2
    try:
        execute = importlib.import_module(module).execute
    except Exception as e:
        log(f"Refusing to start: cannot import adapter {module}: {e}")
        return 2
    if not callable(execute):
        log(f"Refusing to start: adapter {module}.execute is not callable")
        return 2
    lock_f = open(LOCK_FILE, "w", encoding="utf-8")
    try:
        fcntl.flock(lock_f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        log(f"[{cfg['worker_id']}] Another worker is already running (lock held). Exiting, no duplicate.")
        return 3
    PID_FILE.write_text(str(os.getpid()), encoding="utf-8")
    signal.signal(signal.SIGTERM, _request_stop)
    signal.signal(signal.SIGINT, _request_stop)
    try:
        return run_loop(cfg, execute)
    finally:
        try:
            PID_FILE.unlink(missing_ok=True)
        except Exception:
            pass
        try:
            fcntl.flock(lock_f, fcntl.LOCK_UN)
            lock_f.close()
        except Exception:
            pass


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
