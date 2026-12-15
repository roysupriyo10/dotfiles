"""Markdown for a conversation, shared by the adapters.

Events come in order as (kind, text): "you" for what the person wrote, "agent"
for the agent's replies, "tool" for the name of a tool the agent used. Messages
sit under ## headings, and each run of tool calls becomes one summary line.
"""


def tool_summary(names):
    unique = ", ".join(dict.fromkeys(names))
    return "⏺ %d tool call%s: %s" % (len(names), "" if len(names) == 1 else "s", unique)


def render(events, agent):
    out, speaker, tools = [], None, []

    def add(who, text):
        nonlocal speaker
        if who != speaker:
            out.append("## " + who)
            speaker = who
        out.append(text)

    def add_tools():
        if tools:
            add(agent, tool_summary(tools))
            tools.clear()

    for kind, text in events:
        if kind == "tool":
            tools.append(text)
            continue
        add_tools()
        add("You" if kind == "you" else agent, text)
    add_tools()
    return "\n\n".join(out)
