#!/bin/bash
# ATLAS ORBITA: v10.0 - THE FINAL CORE
# Deploys the fully autonomous trading ecosystem with an aimlapi.com-integrated AI Brain.
# Run on a fresh Ubuntu 22.04 LTS instance with: sudo bash setup_vps.sh

set -e
export DEBIAN_FRONTEND=noninteractive

echo "╔════════════════════════════════════════════════════════════╗"
echo "║      ATLAS ORBITA: v10.0 - THE FINAL CORE (aimlapi)        ║"
echo "║                 Deployment Starting…                       ║"
echo "╚════════════════════════════════════════════════════════════╝"

# ========================== SYSTEM SETUP ==========================
echo "### STEP 1: SYSTEM UPDATE & DEPENDENCIES ###"
apt-get update -y && apt-get upgrade -y
apt-get install -y -q \
    build-essential clang-14 llvm-14 libelf-dev libpcap-dev \
    python3.10 python3.10-venv python3-pip \
    git curl wget net-tools iproute2 \
    libbpf-dev linux-headers-$(uname -r) systemd jq htop iftop

# ========================== PROJECT STRUCTURE ==========================
echo "### STEP 2: CREATING PROJECT STRUCTURE ###"
mkdir -p /opt/atlasorbita/{brain,network,logs,config,data}
cd /opt/atlasorbita

# ========================== KERNEL MODULE (UPGRADED with SYSFS) ==========================
echo "### STEP 3: BUILDING ZERO-WINDOW HOLD KERNEL MODULE ###"

cat << 'EOF' > network/zero_window.c
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/netfilter.h>
#include <linux/netfilter_ipv4.h>
#include <linux/ip.h>
#include <linux/tcp.h>
#include <linux/inet.h>

static bool enable_hold = 0;
module_param(enable_hold, bool, 0644);
MODULE_PARM_DESC(enable_hold, "Enable/disable Zero-Window TCP Hold (1=on, 0=off)");

static char *target_ip_str = "127.0.0.1";
module_param(target_ip_str, charp, 0644);
MODULE_PARM_DESC(target_ip_str, "Target IP address for the hold");

static unsigned int hook_func(void *priv, struct sk_buff *skb, const struct nf_hook_state *state) {
    struct iphdr *iph;
    struct tcphdr *tcph;
    __be32 target_ip_val;

    if (!enable_hold || !skb) return NF_ACCEPT;

    iph = ip_hdr(skb);
    if (!iph || iph->protocol != IPPROTO_TCP) return NF_ACCEPT;

    if (in4_pton(target_ip_str, -1, (u8 *)&target_ip_val, '\0', NULL) == 0) return NF_ACCEPT;

    if (iph->daddr != target_ip_val && iph->saddr != target_ip_val) return NF_ACCEPT;

    tcph = tcp_hdr(skb);
    if (!tcph) return NF_ACCEPT;

    tcph->window = 0;
    skb->ip_summed = CHECKSUM_UNNECESSARY;
    return NF_ACCEPT;
}

static struct nf_hook_ops nfho = {
    .hook = hook_func,
    .hooknum = NF_INET_PRE_ROUTING,
    .pf = PF_INET,
    .priority = NF_IP_PRI_FIRST,
};

static int __init zero_window_init(void) {
    if (nf_register_net_hook(&init_net, &nfho)) return -1;
    printk(KERN_INFO "Atlas Orbita: Zero-Window Module v10.0 Loaded.\n");
    return 0;
}

static void __exit zero_window_exit(void) {
    nf_unregister_net_hook(&init_net, &nfho);
    printk(KERN_INFO "Atlas Orbita: Zero-Window Module Unloaded.\n");
}

module_init(zero_window_init);
module_exit(zero_window_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("Atlas Orbita");
MODULE_DESCRIPTION("Sysfs-controllable Zero-Window Hold");
EOF

cat << 'EOF' > network/Makefile
obj-m := zero_window.o
EOF

(cd network && make -C /lib/modules/$(uname -r)/build M=$(pwd) modules)
insmod network/zero_window.ko || echo "Kernel module might already be loaded."
echo "zero_window" > /etc/modules-load.d/atlas-orbita.conf

# ========================== PYTHON BRAIN (UPGRADED FOR AIMLAPI.COM) ==========================
echo "### STEP 4: CREATING THE AUTONOMOUS PYTHON BRAIN ###"

cat << 'EOF' > brain/atlas_orbita.py
#!/usr/bin/env python3
"""
╔══════════════════════════════════════════════════════════════════════════════╗
║        ATLAS ORBITA: v10.0 - THE FINAL CORE (aimlapi.com Ready)              ║
║   Multi-Layer AI · Sysfs Zero-Window · Ghost Hold · Atomic State · 24/7      ║
╚══════════════════════════════════════════════════════════════════════════════╝
"""
import asyncio, os, sys, json, time, hmac, hashlib, logging, re, math, subprocess
from pathlib import Path
from datetime import datetime
from collections import deque
from enum import Enum, auto
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

# ========================== AUTO INSTALL & LOAD ENV ==========================
def bootstrap():
    deps = {"dotenv": "python-dotenv", "websockets": "websockets", "httpx": "httpx", "numpy": "numpy"}
    import importlib.util, subprocess
    for module, package in deps.items():
        if importlib.util.find_spec(module) is None:
            subprocess.check_call([sys.executable, "-m", "pip", "install", package])
bootstrap()
from dotenv import load_dotenv
import numpy as np
load_dotenv('/opt/atlasorbita/config/.env')

# ========================== CONFIGURATION ==========================
@dataclass
class Config:
    mexc_api_key: str = os.getenv("MEXC_API_KEY", "")
    mexc_secret: str = os.getenv("MEXC_SECRET", "")
    aiml_api_key: str = os.getenv("AIML_API_KEY", "")
    primary_model: str = os.getenv("PRIMARY_MODEL", "deepseek-ai/DeepSeek-V4-Pro")
    fallback_models: List[str] = field(default_factory=lambda: os.getenv("FALLBACK_MODELS", "openai/gpt-5.2,google/gemini-3-flash").split(','))
    symbol: str = os.getenv("SYMBOL", "BTCUSDT")
    base_stake: float = float(os.getenv("BASE_STAKE", "100.0"))
    usage_rate: float = float(os.getenv("USAGE_RATE", "0.25"))
    comp_profit_share: float = float(os.getenv("COMP_PROFIT_SHARE", "0.50"))
    min_gap: float = float(os.getenv("MIN_GAP", "5.0"))
    min_spread: float = float(os.getenv("MIN_SPREAD", "0.003"))
    profit_exit_drop: float = float(os.getenv("PROFIT_EXIT_DROP", "0.0015")) # 0.15% drop from peak
    hold_time: float = float(os.getenv("HOLD_TIME", "20.0"))
    max_drawdown: float = float(os.getenv("MAX_DRAWDOWN", "0.01")) # 1% Stop Loss
    mexc_ip: str = os.getenv("MEXC_IP", "52.74.124.83")
    interface: str = os.getenv("INTERFACE", "eth0")
    enable_stealth: bool = os.getenv("ENABLE_STEALTH", "false").lower() == "true"
    enable_ghost_hold: bool = os.getenv("ENABLE_GHOST_HOLD", "false").lower() == "true"
    artificial_delay: float = float(os.getenv("ARTIFICIAL_DELAY", "4.0"))
    dry_run: bool = os.getenv("DRY_RUN", "true").lower() == "true"
    log_file: str = "/opt/atlasorbita/logs/atlas.log"
    state_file: str = "/opt/atlasorbita/data/state.json"
    trade_history_file: str = "/opt/atlasorbita/data/trades.json"
    reconnect_delay: float = 5.0

CONFIG = Config()
logging.basicConfig(level=logging.INFO, format='%(asctime)s [%(levelname)s] %(message)s', handlers=[logging.FileHandler(CONFIG.log_file), logging.StreamHandler(sys.stdout)])
logger = logging.getLogger("ATLAS-ORBITA")

# ========================== CORE DATA STRUCTURES ==========================
class State(Enum): IDLE, ENTERING_POSITION, IN_POSITION, EXITING = auto(), auto(), auto(), auto()
class ExitReason(Enum): STOP_LOSS, TIMEOUT, TRAILING_STOP = auto(), auto(), auto()

@dataclass
class Position:
    entry_price: float; quantity: float; entry_time: float; stake: float; order_id: str; metadata: Dict = field(default_factory=dict)

# ========================== ATOMIC STATE & HISTORY MANAGERS ==========================
class StateManager:
    def __init__(self, file_path: str):
        self.file_path = Path(file_path); self.tmp_path = self.file_path.with_suffix('.tmp')
    def save(self, data: Dict):
        try:
            with self.tmp_path.open('w') as f: json.dump(data, f, indent=2)
            os.rename(self.tmp_path, self.file_path)
        except Exception as e: logger.error(f"Failed to save state: {e}")
    def load(self) -> Optional[Dict]:
        if not self.file_path.exists(): return None
        try:
            with self.file_path.open('r') as f: return json.load(f)
        except Exception as e: return None
    def clear(self):
        if self.file_path.exists(): self.file_path.unlink()

class TradeHistoryManager(StateManager):
    def save_trade(self, trade: Dict):
        history = self.load() or []; history.append(trade); self.save(history)
    def load_history(self) -> List[Dict]: return self.load() or []

# ========================== AI BRAIN (aimlapi.com) ==========================
class AIBrain:
    def __init__(self):
        self.client = None
        if CONFIG.aiml_api_key:
            self.client = httpx.AsyncClient(
                base_url="https://api.aimlapi.com/v1",
                headers={"Authorization": f"Bearer {CONFIG.aiml_api_key}", "Content-Type": "application/json"},
                timeout=20.0
            )
        self.models = [CONFIG.primary_model] + CONFIG.fallback_models

    async def should_trade(self, gap: float, spread: float, balance: float) -> bool:
        if not self.client: return True # Default to yes if AI is not configured
        prompt = f"Arbitrage opportunity: gap=${gap:.2f}, spread={spread:.4%}. My balance is ${balance:.2f}. Is this a high-probability, low-risk entry? Answer with only JSON: {{\"trade\": boolean, \"confidence\": float, \"reason\": \"string\"}}"
        for model in self.models:
            try:
                resp = await self.client.post("/chat/completions", json={"model": model, "messages": [{"role": "user", "content": prompt}], "temperature": 0.1, "max_tokens": 100})
                if resp.status_code == 200:
                    data = resp.json()["choices"][0]["message"]["content"]
                    decision = json.loads(re.search(r'\{.*\}', data, re.DOTALL).group())
                    if decision.get("trade") and decision.get("confidence", 0) > 0.75:
                        logger.info(f"🧠 AI says YES (model: {model}, confidence: {decision['confidence']:.0%}): {decision.get('reason')}")
                        return True
                    else:
                        logger.info(f"🧠 AI says NO (model: {model}, confidence: {decision.get('confidence', 0):.0%}): {decision.get('reason', 'Low confidence')}")
                        return False
            except Exception as e:
                logger.warning(f"AI model {model} failed: {e}. Trying fallback.")
        logger.warning("All AI models failed. Proceeding without AI confirmation.")
        return True

# ========================== NETWORK WARFARE & TRADING ENGINE ==========================
class NetworkWarfareEngine:
    def __init__(self): self.ghost_hold_active = False
    def _run_cmd(self, cmd: List[str]):
        if os.geteuid() == 0: subprocess.run(cmd, check=False, capture_output=True)
    def _set_sysfs(self, param: str, value: str):
        self._run_cmd(["sh", "-c", f"echo {value} > /sys/module/zero_window/parameters/{param}"])
    async def set_zero_window(self, active: bool):
        if not CONFIG.enable_stealth: return
        self._set_sysfs("target_ip_str", CONFIG.mexc_ip); self._set_sysfs("enable_hold", "1" if active else "0")
    async def set_ghost_hold(self, active: bool, delay_ms: int = 0):
        if not CONFIG.enable_ghost_hold: return
        self._run_cmd(["tc", "qdisc", "del", "dev", CONFIG.interface, "root"])
        if active: self._run_cmd(["tc", "qdisc", "add", "dev", CONFIG.interface, "root", "netem", "delay", f"{delay_ms}ms"])
        self.ghost_hold_active = active

class HyperTradingEngine:
    def __init__(self):
        self.network = NetworkWarfareEngine(); self.ai = AIBrain(); self.state = State.IDLE
        self.position: Optional[Position] = None; self.balance = CONFIG.base_stake * 10
        self.trade_history = []; self.performance = {"win_rate": 0.0, "pnl": 0.0}
        self.trade_lock = asyncio.Lock(); self.last_trade_time = 0; self.consecutive_losses = 0
        self.compounded_profit = 0.0; self.daily_pnl = 0.0; self.current_day = datetime.now().day
        self.state_mgr = StateManager(CONFIG.state_file); self.history_mgr = TradeHistoryManager(CONFIG.trade_history_file)
        self.mexc = MEXCClient(); self.mexc_prices = deque(maxlen=100); self.binance_prices = deque(maxlen=100)

    async def initialize(self):
        s = self.state_mgr.load()
        if s and "position" in s and s["position"]:
            self.position = Position(**s["position"]); self.balance = s.get("balance", self.balance)
            self.compounded_profit = s.get("compounded_profit", 0.0); self.state = State.IN_POSITION
            logger.warning(f"🔁 Recovered position: {self.position.quantity} @ ${self.position.entry_price}")
        self.trade_history = self.history_mgr.load_history(); self._update_performance()
        if not CONFIG.dry_run:
            bal = await self.mexc.get_balance(); self.balance = bal if bal is not None else self.balance
        logger.info(f"⚡ ENGINE v10.0 | Mode: {'LIVE' if not CONFIG.dry_run else 'DRY RUN'} | Balance: ${self.balance:.2f} | PnL: ${self.performance['pnl']:.2f}")

    def _update_performance(self):
        if not self.trade_history: return
        wins = [t['pnl'] for t in self.trade_history if t.get('pnl', 0) > 0]
        self.performance["pnl"] = sum(t.get('pnl', 0) for t in self.trade_history)
        self.performance["win_rate"] = len(wins) / len(self.trade_history) if self.trade_history else 0

    def _can_trade(self) -> bool:
        if datetime.now().day != self.current_day: self.daily_pnl, self.current_day, self.consecutive_losses = 0.0, datetime.now().day, 0
        if self.daily_pnl < -(CONFIG.base_stake * 2): return False
        return self.consecutive_losses < 5 and time.time() - self.last_trade_time > 2 and self.state == State.IDLE

    async def enter(self, price: float, gap: float, spread: float):
        async with self.trade_lock:
            if not self._can_trade(): return
            if not await self.ai.should_trade(gap, spread, self.balance): return

            self.state = State.ENTERING_POSITION
            stake = self.balance * CONFIG.usage_rate + self.compounded_profit * CONFIG.comp_profit_share
            qty = (max(CONFIG.base_stake, stake)) / price

            await self.network.set_ghost_hold(True, int(CONFIG.artificial_delay * 1000)); await self.network.set_zero_window(True)
            try:
                order = await self.mexc.place_order("BUY", qty) if not CONFIG.dry_run else {"orderId": f"dry_{int(time.time())}"}
                if order and "orderId" in order:
                    self.position = Position(price, qty, time.time(), stake, order["orderId"], {"gap": gap})
                    self.state = State.IN_POSITION; self.last_trade_time = time.time()
                    self.state_mgr.save({"position": self.position.__dict__, "balance": self.balance, "compounded_profit": self.compounded_profit})
                    logger.info(f"✅ ENTERED: {qty:.6f} @ ${price:.2f}")
            finally:
                await self.network.set_ghost_hold(False); await self.network.set_zero_window(False)
                if self.state != State.IN_POSITION: self.state = State.IDLE

    async def exit(self, price: float, reason: ExitReason):
        if self.state != State.IN_POSITION: return
        async with self.trade_lock:
            if not self.position: return
            self.state = State.EXITING
            pnl = (price - self.position.entry_price) * self.position.quantity
            order = await self.mexc.place_order("SELL", self.position.quantity) if not CONFIG.dry_run else {"orderId": "dry_sell"}
            if order:
                self.balance += pnl; self.daily_pnl += pnl
                if pnl > 0: self.compounded_profit += pnl * CONFIG.comp_profit_share; self.consecutive_losses = 0
                else: self.compounded_profit = max(0, self.compounded_profit + pnl); self.consecutive_losses += 1
                self.history_mgr.save_trade({"pnl": pnl, "reason": reason.name}); self._update_performance()
                logger.info(f"💸 EXITED: PnL: ${pnl:.2f} | Reason: {reason.name}")
                self.position = None; self.state_mgr.clear()
            self.state = State.IDLE

    def manage(self, price: float):
        if self.state != State.IN_POSITION or not self.position: return
        p = self.position
        if price <= p.entry_price * (1 - CONFIG.max_drawdown): asyncio.create_task(self.exit(price, ExitReason.STOP_LOSS))
        elif time.time() - p.entry_time > CONFIG.hold_time: asyncio.create_task(self.exit(price, ExitReason.TIMEOUT))
        else:
            p.metadata["h"] = max(p.metadata.get("h", p.entry_price), price)
            if price < p.metadata["h"] * (1 - CONFIG.profit_exit_drop): asyncio.create_task(self.exit(price, ExitReason.TRAILING_STOP))

# ========================== MEXC CLIENT & DATA COLLECTOR ==========================
class MEXCClient:
    def __init__(self):
        self.api, self.sec = CONFIG.mexc_api_key, CONFIG.mexc_secret.encode(); self.url = "https://api.mexc.com"
        self.client = httpx.AsyncClient(timeout=10.0)
    async def _sign(self, p: Dict) -> str: return hmac.new(self.sec, '&'.join([f'{k}={v}' for k, v in sorted(p.items())]).encode(), hashlib.sha256).hexdigest()
    async def get_balance(self) -> Optional[float]:
        if not self.api: return None
        try:
            p = {"timestamp": int(time.time() * 1000)}; p["signature"] = await self._sign(p)
            r = await self.client.get(f"{self.url}/api/v3/account", params=p, headers={"X-MEXC-APIKEY": self.api})
            for b in r.raise_for_status().json()["balances"]:
                if b["asset"] == "USDT": return float(b["free"])
        except Exception: return None
    async def place_order(self, side: str, qty: float) -> Optional[Dict]:
        if not self.api: return None
        try:
            p = {"symbol": CONFIG.symbol, "side": side, "type": "MARKET", "quantity": f"{qty:.8f}", "timestamp": int(time.time() * 1000)}
            p["signature"] = await self._sign(p)
            r = await self.client.post(f"{self.url}/api/v3/order", json=p, headers={"X-MEXC-APIKEY": self.api})
            return r.raise_for_status().json()
        except Exception as e: logger.error(f"Order failed: {e}"); return None

class MarketDataCollector:
    def __init__(self, e: HyperTradingEngine): self.e, self.run = e, True
    async def _stream(self, uri: str, name: str, h):
        while self.run:
            try:
                async with websockets.connect(uri) as ws: await h(ws)
            except Exception: await asyncio.sleep(CONFIG.reconnect_delay)
    async def _mexc(self, ws):
        await ws.send(json.dumps({"method": "SUBSCRIPTION", "params": [f"spot@public.deals.v3.api@{CONFIG.symbol}"]}))
        async for m in ws: self.e.mexc_prices.append(float(json.loads(m).get("d", {}).get("deals", [{}])[-1].get("p", 0)))
    async def _bina(self, ws):
        async for m in ws: self.e.binance_prices.append(float(json.loads(m).get("a", 0)))
    def start(self):
        asyncio.create_task(self._stream("wss://wbs.mexc.com/ws", "MEXC", self._mexc))
        asyncio.create_task(self._stream(f"wss://stream.binance.com:9443/ws/{CONFIG.symbol.lower()}@bookTicker", "Binance", self._bina))

# ========================== MAIN CONTROLLER ==========================
async def main():
    engine = HyperTradingEngine(); await engine.initialize()
    collector = MarketDataCollector(engine); collector.start()
    logger.info("Waiting for market data..."); await asyncio.sleep(5)
    logger.info("🚀 System is LIVE.")
    try:
        while True:
            if not engine.mexc_prices or not engine.binance_prices: await asyncio.sleep(0.1); continue
            mexc_p, binance_p = engine.mexc_prices[-1], engine.binance_prices[-1]
            if engine.state == State.IDLE:
                gap = binance_p - mexc_p; spread = gap / mexc_p if mexc_p > 0 else 0
                if gap > CONFIG.min_gap and spread > CONFIG.min_spread:
                    logger.info(f"📈 Signal: Gap ${gap:.2f}, Spread {spread:.3%}")
                    asyncio.create_task(engine.enter(mexc_p, gap, spread))
            elif engine.state == State.IN_POSITION: engine.manage(mexc_p)
            await asyncio.sleep(0.01)
    except (KeyboardInterrupt, asyncio.CancelledError): logger.info("Shutdown requested.")
    finally: logger.info("System shutdown complete.")

if __name__ == "__main__":
    if os.geteuid() != 0: CONFIG.enable_stealth, CONFIG.enable_ghost_hold = False, False
    try: asyncio.run(main())
    except KeyboardInterrupt: print("\n✨ System terminated gracefully.")
EOF

# ========================== CONFIG & SYSTEMD ==========================
echo "### STEP 5: CREATING CONFIGURATION & SERVICE FILES ###"

cat << 'EOF' > /opt/atlasorbita/config/.env
# === ATLAS ORBITA v10.0 - THE FINAL CORE ===
# --- API KEYS (REQUIRED) ---
MEXC_API_KEY=your_mexc_api_key_here
MEXC_SECRET=your_mexc_secret_here

# --- AI BRAIN (aimlapi.com) ---
AIML_API_KEY=your_aiml_api_key_here

# --- AI MODELS (Customize if needed) ---
PRIMARY_MODEL=deepseek-ai/DeepSeek-V4-Pro
FALLBACK_MODELS=openai/gpt-5.2,google/gemini-3-flash

# --- TRADING PARAMETERS ---
SYMBOL=BTCUSDT
BASE_STAKE=100.0
USAGE_RATE=0.25
COMP_PROFIT_SHARE=0.50
MIN_GAP=5.0
MIN_SPREAD=0.003
PROFIT_EXIT_DROP=0.0015
HOLD_TIME=20.0
MAX_DRAWDOWN=0.01

# --- NETWORK WARFARE (Requires root) ---
MEXC_IP=52.74.124.83
INTERFACE=eth0
ENABLE_STEALTH=false
ENABLE_GHOST_HOLD=false
ARTIFICIAL_DELAY=4.0

# --- SYSTEM ---
DRY_RUN=true
EOF

cat << 'EOF' > /etc/systemd/system/atlas-orbita.service
[Unit]
Description=Atlas Orbita v10.0 - The Final Core
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
Group=root
WorkingDirectory=/opt/atlasorbita/brain
ExecStart=/opt/atlasorbita/brain/venv/bin/python3 /opt/atlasorbita/brain/atlas_orbita.py
Restart=always
RestartSec=10
StandardOutput=append:/opt/atlasorbita/logs/service.log
StandardError=append:/opt/atlasorbita/logs/error.log
EnvironmentFile=/opt/atlasorbita/config/.env

[Install]
WantedBy=multi-user.target
EOF

# ========================== FINALIZING ==========================
echo "### STEP 6: FINALIZING SETUP ###"
python3.10 -m venv /opt/atlasorbita/brain/venv
/opt/atlasorbita/brain/venv/bin/python3 -m pip install --upgrade pip python-dotenv websockets httpx numpy

systemctl daemon-reload
systemctl enable atlas-orbita.service

echo "╔════════════════════════════════════════════════════════════╗"
echo "║                DEPLOYMENT COMPLETE!                        ║"
echo "╠════════════════════════════════════════════════════════════╣"
echo "║ ACTION REQUIRED:                                           ║"
echo "║ 1. Edit config: nano /opt/atlasorbita/config/.env          ║"
echo "║ 2. Start service: sudo systemctl start atlas-orbita        ║"
echo "║ 3. Monitor logs: tail -f /opt/atlasorbita/logs/atlas.log   ║"
echo "╚════════════════════════════════════════════════════════════╝"
echo "🚀 ATLAS ORBITA v10.0 is ready for command."
