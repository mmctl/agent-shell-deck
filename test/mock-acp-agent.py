#!/usr/bin/env python3
"""Minimal ACP agent for agent-shell-deck integration tests.

Speaks newline-delimited JSON-RPC on stdin/stdout.  The prompt text
selects the behavior:

  "permission"  ask for permission, then end the turn once answered
  "fail"        answer the prompt with a JSON-RPC error
  "exit"        exit immediately without answering
  "slow"        end the turn only when the client cancels it
  "delay"       end the turn by itself after half a second
  "refuse"      end the turn with stop reason "refusal"
  anything else stream one chunk and end the turn

With --fail-new, session/new is answered with a JSON-RPC error.  With
--load, the agent supports session/load, of any session id.
"""

import json
import sys
import threading

SESSION_ID = "mock-session-1"
state = {"prompt_id": None, "permission_id": None, "next_id": 1000}


# The "delay" timer thread writes too.
output_lock = threading.Lock()

def send(obj):
    with output_lock:
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()


def respond(request_id, result=None, error=None):
    message = {"jsonrpc": "2.0", "id": request_id}
    if error is not None:
        message["error"] = error
    else:
        message["result"] = result if result is not None else {}
    send(message)


def chunk(text):
    send({"jsonrpc": "2.0", "method": "session/update",
          "params": {"sessionId": SESSION_ID,
                     "update": {"sessionUpdate": "agent_message_chunk",
                                "content": {"type": "text", "text": text}}}})


def end_turn(reason="end_turn"):
    if state["prompt_id"] is not None:
        respond(state["prompt_id"], {"stopReason": reason})
        state["prompt_id"] = None


def prompt_text(params):
    return " ".join(block.get("text", "") for block in params.get("prompt", [])
                    if isinstance(block, dict)).strip()


def handle_prompt(request_id, params):
    state["prompt_id"] = request_id
    text = prompt_text(params)
    if text == "permission":
        state["next_id"] += 1
        state["permission_id"] = state["next_id"]
        send({"jsonrpc": "2.0", "id": state["permission_id"],
              "method": "session/request_permission",
              "params": {"sessionId": SESSION_ID,
                         "options": [{"optionId": "allow", "name": "Allow",
                                      "kind": "allow_once"},
                                     {"optionId": "reject", "name": "Reject",
                                      "kind": "reject_once"}],
                         "toolCall": {"toolCallId": "tool-1", "status": "pending",
                                      "title": "touch file", "kind": "execute"}}})
    elif text == "fail":
        state["prompt_id"] = None
        respond(request_id, error={"code": -32000, "message": "mock failure"})
    elif text == "exit":
        sys.exit(3)
    elif text == "slow":
        chunk("working")
    elif text == "delay":
        chunk("working")
        threading.Timer(0.5, end_turn).start()
    elif text == "refuse":
        end_turn("refusal")
    else:
        chunk("ok")
        end_turn()


def handle(message):
    method = message.get("method")
    request_id = message.get("id")
    params = message.get("params") or {}
    if method is None:
        # A response to our permission request.
        if request_id == state["permission_id"]:
            state["permission_id"] = None
            outcome = (message.get("result") or {}).get("outcome") or {}
            end_turn("cancelled" if outcome.get("outcome") == "cancelled" else "end_turn")
        return
    if method == "initialize":
        respond(request_id, {"protocolVersion": 1,
                             "agentCapabilities": {"loadSession": "--load" in sys.argv},
                             "authMethods": []})
    elif method == "session/new" and "--fail-new" in sys.argv:
        respond(request_id, error={"code": -32000, "message": "mock session refused"})
    elif method == "session/new":
        respond(request_id, {"sessionId": SESSION_ID,
                             "models": {"currentModelId": "mock-model",
                                        "availableModels": [
                                            {"modelId": "mock-model",
                                             "name": "Mock Model"}]}})
    elif method == "session/load" and "--load" in sys.argv:
        respond(request_id, {})
    elif method == "session/prompt":
        handle_prompt(request_id, params)
    elif method == "session/cancel":
        end_turn("cancelled")
    elif request_id is not None:
        respond(request_id, error={"code": -32601,
                                   "message": "method not found: " + method})


def main():
    for line in sys.stdin:
        line = line.strip()
        if line:
            handle(json.loads(line))


if __name__ == "__main__":
    main()
