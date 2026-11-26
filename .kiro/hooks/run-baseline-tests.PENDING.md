# Hook: run the baseline after every completed task — **待 IDE 内启用 (to be enabled in the IDE)**

Status: **defined but not yet active.** Kiro hooks must be created through the Kiro IDE (hook tool or *Open Kiro Hook UI*) with this repository opened as the workspace. When this file was written, the Kiro workspace was `~/Downloads`, so creating the hook from there would have put it in the wrong `.kiro` directory. Once `~/Downloads/RoundTripKit` is opened as its own workspace, create the hook below. It will be written to `.kiro/hooks/run-baseline-tests.json`; then delete this file.

## Definition (Kiro hook schema v1)

```json
{
  "version": "v1",
  "hooks": [
    {
      "name": "Run baseline tests after task",
      "trigger": "PostTaskExec",
      "action": {
        "type": "command",
        "command": "zsh scripts/baseline.sh"
      }
    }
  ]
}
```

- **Trigger**: `PostTaskExec`, after a spec task is set to completed.
- **Command**: `scripts/baseline.sh` runs `swift test -Xswiftc -warnings-as-errors` when `Package.swift` exists, and `python3 -m unittest discover -s Tests -p 'test_*.py'` when Python tests exist. It exits non-zero on any failure.
- **Timeout**: 300 s recommended (a cold `swift test` build takes about 40 s on the author's Mac).
- **Why PostTaskExec and not PreTaskExec**: the steering rule already requires a green baseline before a task starts; this hook verifies the result automatically after each task. A `PreTaskExec` variant (exit 2 blocks the task) can be added later if the gate needs to be enforced mechanically.
