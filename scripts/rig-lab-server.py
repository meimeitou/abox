#!/usr/bin/env python3
"""Loopback streaming bridge for the ABox desktop and simulator clients."""
import argparse
import http.client
import json
import os
import re
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

PORT = 18765
TOOL = "remote_device_info"
PROMPTS = (
    "请用中文分三句说明流式回答，包含 ABOX 和数字 123。",
    "请调用 remote_device_info 获取对端系统和当前 Unix 时间，原样报告两个值。",
)


def provider(name):
    import yaml
    path = Path.home() / ".omp/agent/models.yml"
    config = yaml.safe_load(path.read_text())["providers"][name]
    url = urlsplit(config["baseUrl"])
    if url.scheme != "https" or not url.hostname or url.username or url.query or url.fragment:
        raise ValueError("Expected an HTTPS provider URL")
    key = config["apiKey"]
    return url, os.environ.get(key, key)


def text_content(message, role, limit):
    if message["role"] != role:
        raise ValueError()
    text = message["content"]
    if isinstance(text, list) and len(text) == 1:
        text = text[0]["text"]
    if not isinstance(text, str) or not text.strip() or len(text) > limit:
        raise ValueError()
    return text


def validate(body, allow_chat=False, models=()):
    main = bool(models)
    if body["model"] not in (models or ("abox-rig",)) or body["stream"] is not True:
        raise ValueError()
    messages = body["messages"]
    if not isinstance(messages, list) or not 2 <= len(messages) <= 44:
        raise ValueError()
    result = messages[-1]["role"] == "tool"
    end = len(messages) - (2 if result else 0)
    if end < 2 or end % 2 or end > (42 if main else 2):
        raise ValueError()
    system = text_content(messages[0], "system", 8192 if main else 1024)
    for index in range(1, end):
        role = "user" if index % 2 else "assistant"
        text = text_content(messages[index], role, 16384 if role == "user" else 32768)
        messages[index] = {"role": role, "content": text}
    question = messages[end - 1]["content"]
    mode = bool(body.get("tools"))
    if not main and (len(question) > 512 or
                     (mode and question != PROMPTS[1]) or
                     (not mode and not allow_chat and question != PROMPTS[0])):
        raise ValueError()
    if main and mode and body["tools"][0]["function"]["name"] == "workspace_files":
        fn=body["tools"][0]["function"]
        if system=="只调用一次 workspace_files，返回 steps 数组和 keyword。按用户顺序规划多步操作。先 search 查找，read 预览文本，duplicates 内容查重，collect 下载，organize 按类型归档下载副本，mkdir 创建目录，copy 在来源复制，rename 加前缀，move 移动，trash 放入回收站。仅包含明确请求的操作。keyword 只逐字提取文件名关键词，匹配全部用空字符串。不要输出路径或设备。":
            schema={"type":"object","properties":{"steps":{"type":"array","items":{"type":"string","enum":["search","read","duplicates","collect","organize","mkdir","copy","rename","move","trash"]}},"keyword":{"type":"string"}},"required":["steps","keyword"],"additionalProperties":False}
            if (result or end != 2 or len(body["tools"]) != 1 or fn["parameters"] != schema
                    or fn["description"] != "Plan ordered steps for a file task. Only use requested operations. keyword is a literal filename substring or empty for all."):
                raise ValueError()
            messages[0]={"role":"system","content":system}
            body["tools"]=[{"type":"function","function":{k:fn[k] for k in ("name","parameters","description")}}]
            return "file_task"
        if result or end!=2 or len(body["tools"])!=1 or system!="只调用一次 workspace_files。查询用 search，查重用 duplicates，批量接收用 collect，分类整理用 organize。keyword 仅逐字摘取用户指定的文件名片段，不含引号和通配符，全部文件使用空字符串。不得猜测结果。":
            raise ValueError()
        schema={"type":"object","properties":{"action":{"type":"string","enum":["search","duplicates","collect","organize"]},"keyword":{"type":"string"}},"required":["action","keyword"],"additionalProperties":False}
        if fn["parameters"]!=schema or fn["description"]!="Choose one file operation. search finds names; duplicates compares contents; collect downloads copies; organize downloads and categorizes copies. keyword is one literal filename substring from the request, or empty for all.":
            raise ValueError()
        messages[0]={"role":"system","content":system}
        body["tools"]=[{"type":"function","function":{k:fn[k] for k in ("name","parameters","description")}}]
        return "workspace_files"
    expected = "Answer concisely in Chinese. No tools are available."
    local = main and mode and body["tools"][0]["function"]["name"] == "list_devices"
    tool = "list_devices" if local else TOOL
    files = mode and not local
    if files:
        expected = "仅按用户本轮明确请求调用一个工具一次。授权目录、搜索文件、请求发送文件使用 remote_files，发送必须照抄完整文件名。系统类型或时间使用 remote_device_info，原样报告 platform 和 unix_time。禁止猜测，拒绝或失败则停止。"
    elif local:
        expected = "请调用一次 list_devices 查询已配对的在线设备，仅列出返回的设备短标识和数量，不要猜测。"
    if system != expected and (not main or mode):
        raise ValueError()
    messages[0] = {"role": "system", "content": system}
    tools = body.get("tools") or []
    file_tool = None
    if files:
        file_tool = next(t["function"] for t in tools if t["function"]["name"] == "remote_files")
        if file_tool["parameters"] != {"type":"object","properties":{"action":{"type":"string","enum":["directories","search","request"]},"value":{"type":"string"}},"required":["action","value"],"additionalProperties":False} or file_tool["description"] != "directories: list shared directories with empty value; search: filename keyword; request: receive one exact filename from the user prompt.":
            raise ValueError()
        tools = [t for t in tools if t["function"] is not file_tool]
    if [t["function"]["name"] for t in tools] != ([tool] if mode else []):
        raise ValueError()
    if mode:
        function = tools[0]["function"]
        if function["parameters"] != {"type":"object", "properties":{}, "additionalProperties":False}:
            raise ValueError()
        description = ("List the short IDs of paired online devices. No arguments." if local else
                       "Read the selected peer's platform and Unix time after one-time approval. No arguments.")
        if function["description"] != description:
            raise ValueError()
        body["tools"] = [{"type":"function", "function":{k:function[k] for k in ("name","parameters","description")}}]
    if file_tool:
        body["tools"].append({"type":"function","function":{k:file_tool[k] for k in ("name","parameters","description")}})
    if result:
        if messages[-2]["role"] != "assistant":
            raise ValueError()
        call, = messages[-2]["tool_calls"]
        if not mode or call["function"]["name"] != tool or call["id"] != messages[-1]["tool_call_id"]:
            raise ValueError()
        answer = json.loads(messages[-1]["content"])
        if local:
            if (set(answer) != {"devices"} or not isinstance(answer["devices"], list)
                    or len(answer["devices"]) > 64
                    or not all(re.fullmatch(r"[a-fA-F0-9]{10}", x) for x in answer["devices"])):
                raise ValueError()
        elif set(answer) != {"platform", "unix_time"} or answer["platform"] not in (
            "android", "macos", "ios", "linux", "windows"
        ) or type(answer["unix_time"]) is not int:
            raise ValueError()
        if not re.fullmatch(r"[A-Za-z0-9_.:-]{1,128}", call["id"]):
            raise ValueError()
        if json.loads(call["function"]["arguments"]) != {}:
            raise ValueError()
        messages[-2] = {"role":"assistant", "tool_calls":[{
            "type":"function", "id":call["id"], "function":{"name":tool,"arguments":"{}"}
        }]}
        messages[-1] = {"role":"tool", "tool_call_id":call["id"], "content":json.dumps(answer)}
        return "result"
    return "tool" if mode else "chat"


def fixture(stage, messages):
    def frame(delta, end=None):
        payload = {"id": "chatcmpl-abox", "created": int(time.time()),
                   "model": "abox-rig", "object": "chat.completion.chunk",
                   "choices": [{"index": 0, "delta": delta, "finish_reason": end}]}
        return b"data: " + json.dumps(payload).encode() + b"\n\n"
    yield frame({"role": "assistant"})
    if stage == "tool":
        yield frame({"tool_calls": [{"index": 0, "id": "call_abox", "type": "function",
                                     "function": {"name": TOOL, "arguments": ""}}]})
        yield frame({"tool_calls": [{"index": 0, "function": {"arguments": "{}"}}]})
        yield frame({}, "tool_calls")
    else:
        sample = messages[-1]["content"] if stage == "result" else "ABOX 123"
        for text in ("离线", "测试 ", sample):
            yield frame({"content": text})
            time.sleep(0.15)
        yield frame({}, "stop")
    yield b"data: [DONE]\n\n"


class Bridge(BaseHTTPRequestHandler):
    timeout = 20

    def log_message(self, *args):
        pass

    def do_GET(self):
        if (not self.server.models or self.path != "/v1/models" or self.headers.get("Origin")
                or self.headers.get("Host") != f"127.0.0.1:{PORT}"
                or self.headers.get("Authorization") != "Bearer abox-loopback"):
            return self.send_error(403)
        data = json.dumps({"object": "list", "data": [{"id": m, "object": "model"}
                                                   for m in self.server.models]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        if (self.path != "/v1/chat/completions" or self.headers.get("Origin")
                or self.headers.get("Host") != f"127.0.0.1:{PORT}"
                or self.headers.get("Authorization") != "Bearer abox-loopback"):
            return self.send_error(403)
        try:
            size = int(self.headers["Content-Length"])
            if not 0 < size <= (524288 if self.server.models else 16384):
                raise ValueError()
            body = json.loads(self.rfile.read(size))
            stage = validate(body, self.server.allow_chat, self.server.models)
            model = body["model"] if self.server.models else self.server.model
        except (KeyError, TypeError, IndexError, ValueError):
            print("Rejected unexpected lab request", flush=True)
            return self.send_error(400)
        upstream = None
        started = False
        count = 0
        finish = None
        start = time.monotonic()
        try:
            if self.server.upstream:
                with self.server.lock:
                    if self.server.remaining <= 0:
                        return self.send_error(429)
                    self.server.remaining -= 1
                url, key = self.server.upstream
                upstream = http.client.HTTPSConnection(url.hostname, url.port, timeout=45)
                payload = {k: body[k] for k in ("messages", "tools") if body.get(k)}
                payload.update(model=model, max_tokens=2048, stream=True)
                if self.server.models:
                    payload["stream_options"] = {"include_usage": True}
                if model.startswith("qwen/"):
                    payload["enable_thinking"] = False
                    payload["chat_template_kwargs"] = {"enable_thinking": False}
                upstream.request("POST", url.path.rstrip("/") + "/chat/completions",
                                 json.dumps(payload).encode(),
                                 {"Authorization": "Bearer " + key, "Content-Type": "application/json",
                                  "Accept": "text/event-stream"})
                lines = upstream.getresponse()
                if lines.status != 200 or lines.headers.get_content_type() != "text/event-stream":
                    print(stage, "upstream status", lines.status, flush=True)
                    return self.send_error(502)
            else:
                lines = fixture(stage, body["messages"])
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            started = True
            for line in lines:
                if line.startswith(b"data:"):
                    count += 1
                    if upstream and b"finish_reason" in line:
                        try:
                            reason = json.loads(line[5:])["choices"][0]["finish_reason"]
                            if reason in ("stop", "tool_calls", "length", "content_filter"):
                                finish = reason
                        except (ValueError, TypeError, KeyError, IndexError):
                            pass
                self.wfile.write(line)
                self.wfile.flush()
                if line.strip() == b"data: [DONE]":
                    break
        except (OSError, http.client.HTTPException) as exc:
            print(stage, type(exc).__name__, flush=True)
            if not started:
                self.send_error(502)
        finally:
            if upstream:
                upstream.close()
            print(stage, count, "SSE frames", finish, round(time.monotonic()-start, 2), "s",
                  model, len(body["messages"]), "messages", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", action="store_true", help="Use OMP instead of fixed local responses")
    parser.add_argument("--allow-chat", action="store_true", help="Permit custom single-turn questions from local clients")
    parser.add_argument("--provider", default="360zhiyun")
    parser.add_argument("--model", default="qwen/qwen3-vl-30b-a3b-instruct")
    parser.add_argument("--main", action="store_true",
                        help="Enable ABox main chat and history for named models on this machine")
    parser.add_argument("--also-model", action="append", default=[],
                        help="Additional model ID accepted in --main mode")
    args = parser.parse_args()
    if args.main and not args.live:
        parser.error("--main requires --live")

    with ThreadingHTTPServer(("127.0.0.1", PORT), Bridge) as server:
        server.upstream = provider(args.provider) if args.live else None
        server.allow_chat = args.allow_chat
        server.model = args.model
        server.models = (args.model, *args.also_model) if args.main else ()
        server.lock = threading.Lock()
        server.remaining = 64 if args.main else 16
        print("Loopback", PORT, args.model if args.live else "offline", flush=True)
        server.serve_forever()
