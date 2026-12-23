"""Synthetic, non-personal JSAV v3 fixture builder for Save Garage v1.68.0 testing.

Matches the EXACT layout required simultaneously by:
  - `xboxsave.check_jsav(b)` (v3 header, 20-byte index, self-hashed JSON blocks,
    and valid JSON body starting with `{"CodeSaveBlocks":[` whose array length
    matches `n_code` and `n_script`).
  - `money._load(b)` / `money._rebuild(b)` (wraps sections inside `head` + `gaps` +
    4-byte `tail`, preserving valid JSON after `money.patch()`!).
  - `money.scan(b)` / `money.patch(b)` (exact SEC_INV, SEC_STAT, SEC_LEDGER keys).
  - `savedit.stat_rows(sec_txt)` / `savedit.apply(b, edits)` (parallel K_BASE, K_QUAL,
    K_OWNER, K_VAL arrays + T_BASE, T_QUAL, T_OWNER tables).
  - `checklist.read(b)` (reads SEC_STAT via featurelib.Stats -> savedit.stat_rows).

Zero personal save data, zero encryption keys, zero copyrighted assets.
"""
from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
ENGINE_DIR = ROOT / "SaveGarage" / "engine"
if ENGINE_DIR.is_dir() and str(ENGINE_DIR) not in sys.path:
    sys.path.insert(0, str(ENGINE_DIR))


def build_synthetic_jsav(cash: int = 12500, bank: int = 3500, test_stat_val: int = 42) -> bytes:
    """Build a valid JSAV v3 container matching retail layout for money, savedit, and checklist."""
    import money

    guid_wallet = 1001
    guid_cash = 1002
    guid_bank_root = 2001
    guid_bank_box = 2002
    guid_bank_money = 2003

    bank_root_item = money.ACCOUNTS["bank"][0]
    box_item, box_slot_type, _box_cap = money.CHECKING_BOXES[0]

    # idx 0 is the wallet container (CASH_SLOT root), idx 1 is the cash amount.
    guids = [guid_wallet, guid_cash, guid_bank_root, guid_bank_box, guid_bank_money]
    parents = [0, guid_wallet, guid_wallet, guid_bank_root, guid_bank_box]
    items = [money.MONEY_CAT, money.MONEY_CAT, bank_root_item, box_item, money.MONEY_CAT]
    slots = [money.CASH_SLOT, money.CASH_SLOT, money.BANKS_SLOT, money.BOX_SLOT, box_slot_type]
    qtys = [1, cash, 1, 1, bank]

    inv_entry = {
        money.K_MAIN: {
            money.K_GUID: {"$data": guids},
            money.K_PARENT: {"$data": parents},
            money.K_ITEM: {"$data": items},
            money.K_SLOT: {"$data": slots},
            money.K_QTY: {"$data": qtys},
        },
        money.K_PARENTS: {"$data": parents},
        money.K_ITEMS: {"$data": []},
    }
    for sub in money.K_SUBLISTS:
        inv_entry[sub] = {money.K_GUID: {"$data": []}}

    sec_inv_obj = {
        "$0x7a47cb05": {
            f"$0x{money.SEC_INV:08x}": {
                "$0x789bdd41": [inv_entry]
            }
        }
    }
    sec_stat_obj = {
        "$0x7a47cb05": {
            f"$0x{money.SEC_STAT:08x}": {
                # int64 money mirror group (protected from direct stat edits by savedit.is_protected)
                "$0x97232209": {
                    "$0x450ce2f0": {"$content": "int64", "$data": [cash, bank, cash + bank, 0]},
                    "$0x92f37a48": {
                        "$data": [
                            money.STAT_CASH,
                            money.STAT_CHECKING,
                            money.STAT_CASH_PLUS_CHECKING,
                            money.STAT_SAVINGS,
                        ]
                    },
                    "$0x4d20ff5b": {"$data": [0, 0, 0, 0]},
                    "$0x46be9d78": {"$data": [1, 1, 1, 1]},
                },
                # Editable int32 stat group (synthetic, non-protected counter for savedit.apply tests)
                "$0x085ee24c": {
                    "$0x450ce2f0": {"$content": "int32", "$data": [test_stat_val]},
                    "$0x92f37a48": {"$data": [0]},
                    "$0x4d20ff5b": {"$data": [0]},
                    "$0x46be9d78": {"$data": [1]},
                },
                money.K_STAT_NAMES: {
                    "$data": (
                        lambda n: [
                            money.joaat("SYNTHETIC_COUNTER") if i == 0
                            else money.joaat(n[i]) if i in n
                            else i
                            for i in range(max(n) + 1)
                        ]
                    )({
                        money.STAT_CASH: "moneyownednowpocket",
                        money.STAT_CHECKING: "moneyownednowbank",
                        money.STAT_CASH_PLUS_CHECKING: "moneyownednow",
                        money.STAT_SAVINGS: "moneyownednowsavings",
                        money.STAT_STASH: "moneyownednowstash",
                    })
                },
                "$0x592f1d24": {"$data": [0]},
                "$0xe93457ea": {"$data": [0, 1, 2]},
            }
        }
    }
    sec_ledger_obj = {
        "$0x24d043f2": {
            f"$0x{money.SEC_LEDGER:08x}": {
                "$0x45a134ec": {
                    money.LEDGER_CHECKING: [],
                    money.LEDGER_SAVINGS: [],
                    money.LEDGER_PENDING: [],
                }
            }
        }
    }

    sections = [
        (money.SEC_INV, json.dumps(sec_inv_obj, separators=(",", ":")).encode("utf-8")),
        (money.SEC_STAT, json.dumps(sec_stat_obj, separators=(",", ":")).encode("utf-8")),
        (money.SEC_LEDGER, json.dumps(sec_ledger_obj, separators=(",", ":")).encode("utf-8")),
    ]

    n_code = len(sections)
    n_script = 0
    body_prefix = b'{"CodeSaveBlocks":['
    # money._rebuild preserves exactly 4 bytes after the last section (`tail = b[end:end+4]`),
    # so `]}\x00\x00` keeps the wrapped JSON valid both before AND after money.patch()!
    body_suffix = b"]}\x00\x00"

    header = b"JSAV" + struct.pack("<III", 3, n_code, n_script)
    cursor = len(header) + 20 * n_code + len(body_prefix)
    index_entries = []
    payload = bytearray(body_prefix)

    for i, (sec_hash, sec_bytes) in enumerate(sections):
        off = cursor
        index_entries.append(struct.pack("<5I", sec_hash, 0, 0, off, len(sec_bytes)))
        payload.extend(sec_bytes)
        cursor += len(sec_bytes)
        if i < len(sections) - 1:
            payload.extend(b",")
            cursor += 1

    payload.extend(body_suffix)
    return header + b"".join(index_entries) + bytes(payload)


if __name__ == "__main__":
    out_path = Path(__file__).parent / "synthetic_save_v3.jsav"
    data = build_synthetic_jsav()
    out_path.write_bytes(data)
    print(f"Wrote synthetic fixture: {out_path} ({len(data)} bytes)")
