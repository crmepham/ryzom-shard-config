#!/usr/bin/env python3
# Classic+ tick logger: one line every 10 seconds in ~/ryzomcore/pipeline/shard_live/tick_log/YYYY-MM-DD.csv, to match
# player reports of lag with numbers. Keeps one servdash_cli --mcp connection open (a process per query would add load).
#   time        local time of the line
#   ticks       game cycles done in the 10 s (100 = on time; fewer = the shard runs slow)
#   loop_avg/loop_max   TS TotalSpeedLoop sampled every 0.5 s, in ms (time to get every service's tock; over 100 = late tick)
#   late        samples with TotalSpeedLoop over 100 ms
#   cpu_wait    /proc/pressure/cpu "some" avg10, % of time threads waited for a core
#   load1       load average over 1 minute
#   players     players online (every 60 s)
import json, os, re, subprocess, sys, time
os.environ.setdefault("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")
HOME = os.path.expanduser("~")
LIVE = f"{HOME}/ryzomcore/pipeline/shard_live"
OUT = f"{LIVE}/tick_log"
CLI = f"{HOME}/ryzomcore/code/tool/servdash_cli/target/release/servdash_cli"
os.makedirs(OUT, exist_ok=True)

class Dash:
    def __init__(self):
        self.p = subprocess.Popen([CLI, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, cwd=LIVE)
        self.n = 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "tick_logger", "version": "1"}})
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
    def send(self, m):
        self.p.stdin.write(json.dumps(m) + "\n"); self.p.stdin.flush()
    def rpc(self, method, params):
        self.n += 1; i = self.n
        self.send({"jsonrpc": "2.0", "id": i, "method": method, "params": params})
        while True:
            line = self.p.stdout.readline()
            if not line: raise EOFError("servdash closed")
            m = json.loads(line)
            if m.get("id") == i: return m
    def cmd(self, process, command):
        r = self.rpc("tools/call", {"name": "run_command", "arguments": {"dashboard": "mainland", "process": process, "command": command, "args": []}})
        return "\n".join(c.get("text", "") for c in r.get("result", {}).get("content", []))

def var(text, name=None):
    # the console answer can carry lines of other clients' commands: read the line of this variable only
    m = re.findall((r"Variable " + name if name else r"") + r"\s*=\s*(-?[0-9.]+)", text)
    return float(m[-1]) if m else None

def cpu_wait():
    try:
        return float(open("/proc/pressure/cpu").readline().split()[1].split("=")[1])
    except Exception:
        return ""

def main():
    dash, players, last_players = None, "", 0.0
    while True:
        try:
            if dash is None: dash = Dash()
            c0, t0 = var(dash.cmd("ts", "TickGameCycle"), "TickGameCycle"), time.time()
            loops = []
            while time.time() - t0 < 10:
                v = var(dash.cmd("ts", "TotalSpeedLoop"), "TotalSpeedLoop")
                if v is not None: loops.append(v)
                time.sleep(0.5)
            c1, t1 = var(dash.cmd("ts", "TickGameCycle"), "TickGameCycle"), time.time()
            if time.time() - last_players > 60:
                players, last_players = str(len(re.findall(r"Name: ", dash.cmd("egs", "displayPlayers")))), time.time()
            ticks = round((c1 - c0) * 10 / (t1 - t0), 1) if c0 is not None and c1 is not None else ""
            row = [time.strftime("%H:%M:%S"), ticks,
                   round(sum(loops) / len(loops)) if loops else "", round(max(loops)) if loops else "",
                   sum(1 for v in loops if v > 100), cpu_wait(), os.getloadavg()[0], players]
        except Exception as e:
            print(f"tick_logger: {e}", file=sys.stderr, flush=True)
            try: dash and dash.p.kill()
            except Exception: pass
            dash = None; time.sleep(10); continue
        path = f"{OUT}/{time.strftime('%Y-%m-%d')}.csv"
        new = not os.path.exists(path)
        with open(path, "a") as f:
            if new: f.write("time,ticks,loop_avg,loop_max,late,cpu_wait,load1,players\n")
            f.write(",".join(str(x) for x in row) + "\n")

if __name__ == "__main__":
    main()
