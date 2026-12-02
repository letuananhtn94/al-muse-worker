# AL Muse Worker v3 — MCP-first

Worker Linux kết nối Hub qua MCP Streamable HTTP `/mcp` với Bearer token. Không fallback REST task. HTTP chỉ truyền file nhị phân.

Đọc [MUSE_PROMPT.md](MUSE_PROMPT.md), [MUSE_SETUP.md](MUSE_SETUP.md), [EXECUTOR_PROTOCOL.md](EXECUTOR_PROTOCOL.md). Adapter queue cần runtime Muse thật đọc và xử lý; không tự thực thi prompt. Không commit worker.env, state hoặc credential. URL mẫu https://hub.example.com.
