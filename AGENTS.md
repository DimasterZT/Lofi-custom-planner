# Notes for agents

- Start the owner's planner only with `Run.ps1` (or the owner's startup shortcut through `explorer.exe`). Never run `src\Plan.ps1` directly from an agent shell or Orca terminal: when that terminal closes, Windows ends the whole process tree silently, without crash events.
- Do not close or restart the owner's running planner without a reason. It may hold an unsaved draft.
- Run `scripts\Check.ps1` and `Plan.ps1 -Verify` on a separate hidden Windows desktop, so no test window reaches the owner's screen or taskbar.
- Why the planner stopped: read `src\planner-data\logs\planner.log`. A «Запуск» line without a later «Планер завершено» line means the process was ended from outside.
- `main` is protected: changes land through a pull request with the «Windows verification» check.
