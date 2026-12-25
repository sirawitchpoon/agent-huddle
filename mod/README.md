# agent-huddle-usage

A Claude Code mod for [Agent Huddle](../README.md). After each turn it writes how much of your Claude plan is used to
`~/Library/Application Support/AgentHuddle/usage.json`, so the app can show it. The figures are the ones Claude Code
gives to its own status line. It sends nothing anywhere, reads no login, and does nothing on a Mac without the app.

```bash
claude plugin install agent-huddle-usage --marketplace sirawitchpoon/agent-huddle
```
