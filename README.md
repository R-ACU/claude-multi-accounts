<h1 align="center">claude-multi-accounts</h1>

<p align="center">Type <code>claude</code>, pick an account, see how much each one has left.</p>

<p align="center">
  <img src="docs/demo.gif" width="760" alt="Typing claude opens a picker with one card per account: plan, 5-hour and weekly usage. An account gets renamed, emails are shown and hidden, then Claude Code starts with the chosen account.">
</p>

<p align="center"><b>Install</b> (Windows, in PowerShell)</p>

```powershell
irm https://raw.githubusercontent.com/R-ACU/claude-multi-accounts/main/install.ps1 | iex
```

<p align="center">Then open a new terminal and type <code>claude</code>.</p>

---

If you have more than one Claude subscription (work and personal, or a second plan for when the first one runs out), Claude Code makes you log out and back in to switch. **claude-multi-accounts** puts a small picker in front of `claude`. Every account keeps its own sign-in, and every account shows its plan and live usage, so you see at a glance which one still has room.

## Features

- **Live usage per account.** The 5-hour window and the weekly limit for every account, fetched from Anthropic when you start. Plans without a 5-hour window, like Ultra, only show the week. Every limit shows when it resets, in red while it is full.
- **Live plan.** Plan names come straight from Anthropic (Pro, Max 5x, Ultra and so on). Cancel a subscription and the account shows Free once it runs out.
- **Renewal date.** The bottom right of each card shows when the subscription renews (`renews Dec 18`). Anthropic only reports when a subscription started, so the date is counted on monthly from there; yearly plans or a plan change can move the real date.
- **Names you choose.** Press `r` and type a name right in the card, like Work or Personal. It shows in front of the plan.
- **Add accounts from the menu.** Pick **+ Add account** and sign in once in the browser.
- **Streamer-safe.** Email addresses never appear on screen unless you press `e`.
- **One setup for all accounts.** Skills, agents, plugins, commands, `CLAUDE.md`, settings and session history are shared, so `claude --resume` finds a session no matter which account started it.
- **Scripts keep working.** Pipes, `claude -p` and `claude --version` skip the menu and use the last account.

## Keys

| Key | Does |
| :--- | :--- |
| `↑` `↓` (or `j` `k`, `Tab`) | select |
| `Enter` | start Claude Code with the selected account |
| `1` to `9` | start that account right away |
| `r` | rename the selected account (empty name removes it) |
| `+` or `a` | add an account |
| `e` | show or hide email addresses |
| `x` | forget an account (its folder stays on disk) |
| `Esc` | quit |

Arguments go through to Claude Code unchanged: `claude --resume` shows the picker, then resumes with the account you pick.

## Adding an account

Pick **+ Add account**. Your browser opens claude.ai: sign in with the account you want to add. If the browser is still signed in to an account that is already in the list, claude-multi-accounts notices and does not add it twice. Log out on claude.ai, then pick **+ Add account** again.

Accounts you are already signed in to are picked up on the first start: `~\.claude` and every signed-in `~\.claude-*` folder.

If a sign-in expires, the card says **signed out**. Select it and press Enter to sign in again; claude-multi-accounts checks that the browser signed in to the same account and not another one.

Anthropic ends every sign-in about four weeks after it, however often it is renewed. In its last 7 days the card shows the time left in the top right of its frame (`sign-in 5d`), in amber from the day before.

## How it works

- Each account is its own Claude Code config folder (`~\.claude`, `~\.claude-2`, ...), started with `CLAUDE_CONFIG_DIR`, the variable Claude Code itself reads. Shared parts link back to `~\.claude` (junctions for folders, hard links for files), so nothing exists twice.
- Usage and plan come from the endpoints behind Claude Code's own `/usage` screen, called with each account's sign-in. They are not a documented public API and may change. They are also rate limited, so claude-multi-accounts asks at most every two minutes; if a request fails, the card shows the last known values in grey with their age.
- Access tokens expire after a few hours. To show live numbers for accounts you have not used in a while, claude-multi-accounts renews them the way Claude Code does, and takes Claude Code's own lock files first, so it never collides with a running session.
- Nothing is sent anywhere except those requests to Anthropic. The account list lives in `~\.claude-multi-accounts.json`.

Works in Windows PowerShell, PowerShell 7, CMD and Git Bash, also inside Windows Terminal and the terminals of VS Code and other editors. No admin rights needed. The installer puts one script in `%LOCALAPPDATA%\claude-multi-accounts`, adds a `claude` function to your PowerShell profiles (5.1 and 7, so PowerShell 7 works even if you install it later), a `claude` macro for CMD and, if you have Git, a `claude` function in `~/.bashrc`. Programs that start Claude Code themselves, such as editors and agent tools, are not affected: they keep their own account and arguments. A PowerShell started with `-NoProfile` skips the picker and runs Claude Code directly.

## Uninstall

```powershell
& "$env:LOCALAPPDATA\claude-multi-accounts\install.ps1" -Uninstall
```

Your account folders and the list stay. To delete an extra account folder such as `~\.claude-2`, use Explorer or `cmd /c rmdir /s /q "%USERPROFILE%\.claude-2"`. Avoid `Remove-Item -Recurse` in Windows PowerShell for this: it can follow the links into your main `~\.claude` folder.

## Notes

- Windows 10 and 11 for now. Linux and macOS are planned.
- Not affiliated with Anthropic. Use it with accounts you own. It switches between accounts; it does not rotate them to get around limits.

## License

MIT
