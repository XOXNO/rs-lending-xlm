"""Offline checks of the vault flow: its actions, its amounts and its events."""
import copy
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SOURCE = (HERE / 'flows/vault.sh').read_text()
UNIT = 10**7
VAULT = 'CVAULT'

# Answers for one correct run: 1000 in, 600 to the pool, 700 out, 300 out.
VIEWS = {'vlt_asset': 'CVLT', 'vlt_max_deposit_refused': 0, 'vlt_preview_deposit': 1000 * UNIT * 10**6,
         'vlt_shares': 1000 * UNIT * 10**6, 'vlt_assets_after_supply': 1000 * UNIT,
         'vlt_max_redeem': 300 * UNIT * 10**6, 'vlt_supply_closed': 0, 'vlt_assets_closed': 0,
         'vlt_apr': {'before_fees': '0', 'after_fees': '0'}, 'vlt_state_closed': {'accounts': {}}}
# Balance reads of the flow, in order.
BALANCES = [10000, 9000, 0, 600, 600, 9000, 9700, 300, 10000]

FLOW = r'''
source "$1/lib/assert.sh"; source "$1/lib/core.sh"; source "$1/lib/protocol.sh"; source "$1/flows/vault.sh"
RUN="$2"; LOG_DIR="$2"; FIXTURE_WASM_DIR="$2"; NET_ARGS=(); INTEG_DIR="$1"
ADMIN=admin ALICE=alice BOB=bob CAROL=carol DAVE=dave ADMIN_ADDR=GADMIN ALICE_ADDR=GALICE BOB_ADDR=GBOB
CAROL_ADDR=GCAROL DAVE_ADDR=GDAVE CONTROLLER=CCTRL POOL=CPOOL PRIMARY_HUB_ID=1 PRIMARY_SPOKE_ID=2 SAC_VLT=CVLT WAD=1
touch "$RUN"/xoxno_vault_{e2e,gate,factory}.wasm; echo 0 > "$RUN/reads"
log() { :; }; phase() { :; }; sleep() { echo "sleep $1" >> "$RUN/calls"; }
for f in deploy_mock_reflector issue_sac trustline mint_to set_mock_price create_market; do eval "$f() { :; }"; done
oracle_cfg_mock_single() { :; }; is_contract_id() { [ "${1:0:1}" = C ]; }; is_wasm_hash() { [ "$1" = hash ]; }
save_state() { eval "$1=\$2"; }; extract_signing_hash() { echo tx; }
run_deploy() {
    local name; name=$(basename "$1" .out)
    if [ "$name" = upload_vault ]; then echo hash > "$1"; else echo "C$name" > "$1"; fi
    [ "$name" = upload_vault ] || jq -e type <<<"${@: -1}" >/dev/null || return 1
}
record() { echo "$2 $1 $3${10:+ as ${10}}" >> "$RUN/calls"; }
json_args() { local a; for a in "$@"; do case "$a" in [\{\[]*) jq -e type <<<"$a" >/dev/null || { echo "FAIL json $a" >> "$RUN/calls"; return 1; };; esac; done; }
inv() {
    json_args "$@" || return 1
    echo "ok $1 $5" >> "$RUN/calls"
    case "$1" in vlt_factory_deploy) echo CVAULT;; vlt_submit_cap) echo 1;; vlt_submit_vetoed) echo 2;; esac
}
xfail() { json_args "$@" || return 1; echo "xfail $1 $6" >> "$RUN/calls"; }
view() { echo "read $1 $4" >> "$RUN/calls"; jq -c --arg l "$1" '.[$l]' "$RUN/views.json"; }
balance() {
    local n; n=$(cat "$RUN/reads"); echo $((n + 1)) > "$RUN/reads"
    jq -r --argjson n "$n" '.[$n]' "$RUN/balances.json"
}
verify_candidate_contract() { record "$1" ok assert; }
assert_vault_events() { record "$1" ok assert; }
_assert_fail() { echo "FAIL $1" >> "$RUN/calls"; return 1; }
flow_vault
'''


def run_flow(views=None, balances=None):
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        (root / 'views.json').write_text(json.dumps(VIEWS | (views or {})))
        (root / 'balances.json').write_text(json.dumps([b * UNIT for b in balances or BALANCES]))
        result = subprocess.run(['bash', '-c', FLOW, '_', str(HERE), directory], capture_output=True, text=True)
        calls = (root / 'calls').read_text().splitlines()
    return result, calls


def event(topics, data, contract=VAULT):
    scval = lambda v: {'i128': str(v)} if isinstance(v, int) else {'address': v}
    return {'type': 'contract', 'contract_id': contract, 'body': {'v0': {
        'topics': [{'symbol': topics[0]}, *map(scval, topics[1:])],
        'data': {'map': [{'key': {'symbol': k}, 'val': scval(v)} for k, v in data.items()]}}}}


def events_match(events, expected):
    code = SOURCE.split("<<'PYVLTEVENTS'\n", 1)[1].split('\nPYVLTEVENTS', 1)[0]
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        # Stands for the XDR decoder. Its own tests are in test_receipts.py.
        (root / 'receipts.py').write_text('def decode(kind, value):\n    return value\n')
        meta = {'v4': {'operations': [{'events': events}]}}
        (root / 'receipt.json').write_text(json.dumps({'result': {'resultMetaXdr': meta}}))
        return subprocess.run([sys.executable, '-c', code, directory, str(root / 'receipt.json'), VAULT,
                               json.dumps(expected)], capture_output=True, text=True).returncode == 0


class VaultFlow(unittest.TestCase):
    def test_a_correct_run_emits_every_required_action(self):
        result, calls = run_flow()
        self.assertEqual(result.returncode, 0, result.stderr + '\n'.join(calls))
        case = next(c for c in json.loads((HERE / 'cases.json').read_text()) if c['id'] == 'flow_vault')
        # An upload can find its Wasm installed, so it is no proof of a deployment.
        self.assertIn('ok upload_vault upload', calls)
        calls = [c.removesuffix(' as deployment') for c in calls]
        required = {f"{a['status']} {a['label']} {a['method']}" for a in case['required_actions']}
        self.assertEqual(required - set(calls), set())
        # A new check must also be a required action.
        emitted = {c for c in calls if c.split()[1].startswith('vlt_') and not c.startswith('sleep')}
        self.assertEqual(emitted - required, set())
        # The flow waits for longer than the timelock before it executes.
        self.assertIn('sleep 80', calls)

    def test_a_wrong_view_fails_the_run(self):
        for label, value in VIEWS.items():
            wrong = {'accounts': {'2': '9'}} if label == 'vlt_state_closed' else \
                {'before_fees': '0', 'after_fees': '1'} if label == 'vlt_apr' else \
                'COTHER' if label == 'vlt_asset' else value + 1
            with self.subTest(label=label):
                result, _ = run_flow({label: wrong})
                self.assertNotEqual(result.returncode, 0)

    def test_a_wrong_balance_fails_the_run(self):
        for index in range(len(BALANCES)):
            with self.subTest(read=index):
                balances = list(BALANCES)
                balances[index] += 1
                result, _ = run_flow(balances=balances)
                self.assertNotEqual(result.returncode, 0)

    def test_events_must_match_exactly(self):
        user = 'GALICE'
        mint = event(['mint', user], {'amount': 5})
        deposit = event(['deposit', user, user, user], {'assets': 1, 'shares': 5})
        expected = [[['mint', user], {'amount': '5'}],
                    [['deposit', user, user, user], {'assets': '1', 'shares': '5'}]]
        # Events of other contracts and other vault events do not count.
        noise = [event(['mint', user], {'amount': 9}, 'CPOOL'), event(['approve', user], {'amount': 9})]
        self.assertTrue(events_match([noise[0], mint, noise[1], deposit], expected))
        wrong = copy.deepcopy(deposit)
        wrong['body']['v0']['data']['map'][1]['val']['i128'] = '6'
        for events in ([mint], [deposit], [deposit, mint], [mint, mint, deposit], [mint, wrong], []):
            with self.subTest(events=len(events)):
                self.assertFalse(events_match(events, expected))


if __name__ == '__main__':
    unittest.main()
