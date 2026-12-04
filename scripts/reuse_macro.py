"""Normalize guarded immediate operands in sparse GAS macro exports."""

import re


TOKEN = re.compile(r"[.A-Za-z_][.A-Za-z_0-9]*")
LITERAL_INSTRUCTION = re.compile(
    r"[ \t]*(?:(?:(?:mov|lea|add|sub|cmp|test|and|or|xor|push|pop|inc|dec|shl|shr)[bwlq]"
    r"|mov[sz][bwl][wlq])[ \t]+[ .\t%$(),+\-\\a-zA-Z0-9_]+"
    r"|j(?:e|ne|z|nz|b|be|a|ae|mp)[ \t]+[0-9]+[fb][ \t]*"
    r"|[0-9]+:[ \t]*|syscall[ \t]*)"
)
CONSTANT_IMMEDIATE = re.compile(r"(?<=[ \t,])\$([A-Za-z_][A-Za-z0-9_]*)(?=[ \t]*(?:,|$))")
GUARDED_EQUATE = re.compile(r"\.ifndef ([A-Za-z_][A-Za-z0-9_]*)\n\.equ \1, (-?[0-9]+)\n\.endif\n")


SPARSE_INCLUDE = re.compile(r'\.include "asmr-reuse/([^/"\n]+)/([^/"\n]+)\.inc"\n')
DIRECT_CALL = re.compile(r"[ \t]*callq?[ \t]+([.A-Za-z_][.A-Za-z_0-9]*)[ \t]*")


def literal_macro(macro, equates, calls=()):
    lines = macro.splitlines()
    if equates.keys() & set(TOKEN.findall(lines[0].partition("#")[0])):
        return None
    used = set()

    def immediate(match):
        name = match[1]
        if name not in equates:
            return match[0]
        used.add(name)
        return f"${equates[name]}"

    for i in range(1, len(lines) - 1):
        code, marker, comment = lines[i].partition("#")
        if not code.strip():
            continue
        call = DIRECT_CALL.fullmatch(code)
        if not LITERAL_INSTRUCTION.fullmatch(code) and not (call and call[1] in calls):
            return None
        code = CONSTANT_IMMEDIATE.sub(immediate, code)
        if equates.keys() & set(TOKEN.findall(code)):
            return None
        lines[i] = code + marker + comment
    return "\n".join(lines).encode() if used == equates.keys() else None


def exported_macro_source(data, symbol, guard, macro_event, requires=()):
    source = data.decode()
    prefix = f".ifndef {guard}\n.equ {guard}, 1\n"
    suffix = "\n.endif\n"
    if not source.startswith(prefix) or not source.endswith(suffix):
        return None
    end = len(prefix)
    equates = {}
    while match := GUARDED_EQUATE.match(source, end):
        name, value = match.groups()
        if name in equates:
            return None
        equates[name] = value
        end = match.end()
    dependencies = {entry for entry, _ in requires}
    while include := SPARSE_INCLUDE.match(source, end):
        if "::".join(include.groups()) not in dependencies:
            return None
        end = include.end()
    body = source[end:-len(suffix)]
    match = macro_event.fullmatch(body)
    if (not match or match[1] != symbol
            or re.search(r"(?:^|;|:)[ \t]*\.(?:include|incbin)\b", body, re.M)):
        return None
    return literal_macro(body, equates, {entry.split("::")[1] for entry in dependencies}) if equates else body.encode()
