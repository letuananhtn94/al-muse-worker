"""Stateless Streamable HTTP MCP client for the Hub; no REST task fallback.

Local adaptation (v3.1): the MCP token lives in the platform secret store
(connection custom.muse-hub), never in a file. Each call fetches a fresh
surrogate from authd; Sentinel swaps it for the real token on egress to the
registered host. If MUSE_MCP_TOKEN is set in worker.env (32+ chars) it is
used instead, for operators who provide the token directly.
"""
import json
import re
import sys
import uuid
import hashlib
from pathlib import Path


def _auth_token(cfg):
    token = (cfg.get("mcp_token") or "").strip()
    if token:
        return token
    sys.path.insert(0, "/opt/muse/skills/custom-connector-setup/bin")
    from dynamic_credentials import dynamic_credential_entry
    return dynamic_credential_entry("custom.muse-hub", "access_token")["surrogate"]

def rpc(client,cfg,method,params=None,notification=False):
    msg={"jsonrpc":"2.0","method":method,"params":params or {}}
    if not notification: msg["id"]=uuid.uuid4().hex
    headers={"Authorization":"Bearer "+_auth_token(cfg),"Accept":"application/json, text/event-stream"}
    response=client.post(cfg["hub_url"]+"/mcp",json=msg,headers=headers)
    response.raise_for_status()
    if notification: return None
    if "text/event-stream" in response.headers.get("content-type",""):
        messages=[json.loads(line[5:].strip()) for line in response.text.splitlines() if line.startswith("data:")]
        data=next((x for x in messages if x.get("id")==msg["id"]),None)
    else: data=response.json()
    if not data or data.get("id")!=msg["id"] or "error" in data: raise RuntimeError("MCP RPC failed: "+method)
    return data["result"]

def call(client,cfg,name,args):
    rpc(client,cfg,"initialize",{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"al-muse-worker","version":"3"}})
    rpc(client,cfg,"notifications/initialized",notification=True)
    result=rpc(client,cfg,"tools/call",{"name":name,"arguments":args})
    if result.get("isError"): raise RuntimeError("MCP tool failed: "+name)
    if isinstance(result.get("structuredContent"),dict): return result["structuredContent"]
    for item in result.get("content",[]):
        if item.get("type")=="text":
            value=json.loads(item["text"])
            if isinstance(value,dict): return value
    raise RuntimeError("Invalid MCP tool result")

def upload(client,cfg,path,job_id=None):
    path=Path(path)
    info=call(client,cfg,"prepare_upload",{"name":path.name,"worker_id":cfg["worker_id"]})
    if path.stat().st_size>info["max_bytes"]: raise ValueError("File too large")
    url=info["upload_path"]
    if not url.startswith("/api/files?"): raise ValueError("Invalid upload path")
    with path.open("rb") as f:
        response=client.post(cfg["hub_url"]+url,content=f,headers={"Authorization":"Bearer "+_auth_token(cfg),"Content-Type":"application/octet-stream"})
    response.raise_for_status()
    result=response.json()
    if job_id: call(client,cfg,"attach_file",{"file_id":result["file_id"],"job_id":job_id})
    return result

def download(client,cfg,file_id,dest):
    if not re.fullmatch("[0-9a-f]{32}",file_id): raise ValueError("Invalid file ID")
    info=call(client,cfg,"get_file",{"file_id":file_id})
    dest=Path(dest)
    dest.parent.mkdir(parents=True,exist_ok=True)
    tmp=dest.with_name(dest.name+"."+uuid.uuid4().hex+".part")
    h=hashlib.sha256()
    size=0
    try:
        with client.stream("GET",cfg["hub_url"]+"/api/files/"+file_id,headers={"Authorization":"Bearer "+_auth_token(cfg)}) as response:
            response.raise_for_status()
            with tmp.open("xb") as f:
                for b in response.iter_bytes():
                    size+=len(b)
                    if size>info["size"]: raise ValueError("Size mismatch")
                    h.update(b); f.write(b)
        if size!=info["size"] or h.hexdigest()!=info["sha256"]: raise ValueError("Checksum mismatch")
        tmp.replace(dest)
    finally: tmp.unlink(missing_ok=True)
    return info
