"""Normalize guarded immediate operands in sparse GAS macro exports."""

import re


TOKEN = re.compile(r"[.A-Za-z_][.A-Za-z_0-9]*")
GAS_STATEMENT_TOKEN = re.compile(
    r'''"(?:\\[^\n]|[^"\\\n])*"|'(?:\\[^\n]|[^\n])'?'''
    r"|(?P<comment>/\*.*?\*/|#[^\n]*)|(?P<separator>[;\n])",
    re.S,
)


def macro_statements(macro):
    """Yield GAS statements after the macro declaration, without comments."""
    body = macro.partition("\n")[2]
    parts = []
    start = 0
    for token in GAS_STATEMENT_TOKEN.finditer(body):
        if token.lastgroup is None:
            continue
        parts.append(body[start:token.start()])
        start = token.end()
        if token.lastgroup == "comment":
            parts.append(" ")
        else:
            yield "".join(parts)
            parts.clear()
    yield "".join(parts) + body[start:]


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
BRANCH_TEMPLATE = (
    r".macro gas_je_any width, value, target, immediates:vararg",
    r".irp immediate, \immediates",
    r"cmp\width\() \immediate, \value",
    r"je \target",
    r".endr",
    r".endm",
)
BRANCH_WRAPPER = re.compile(
    r"(?P<header>[ \t]*\.macro[ \t]+[\w.]+[ \t]+(?P<params>[A-Za-z_]\w*(?:[ \t]*,[ \t]*[A-Za-z_]\w*){0,2}))"
    r"[ \t]*\n[ \t]*gas_je_any[ \t]+(?P<width>[bwlq]|\\[A-Za-z_]\w*),"
    r'[ \t]*(?P<value>%[a-z][a-z0-9]*|\\[A-Za-z_]\w*|"\\[A-Za-z_]\w*"),'
    r"[ \t]*(?P<target>\\[A-Za-z_]\w*),[ \t]*(?P<immediates>[^\n]+)\n[ \t]*\.endm[ \t]*"
)
BRANCH_IMMEDIATE = re.compile(r"\$(?:-?[0-9]+|0x[0-9a-fA-F]+|'(?:[A-Za-z0-9 .:/_+-]|\\[nrt])')")
SYSCALL_WRAPPER = re.compile(
    r"(?P<header>[ \t]*\.macro[ \t]+[\w.]+(?:[ \t]+(?P<params>[A-Za-z_]\w*(?:[ \t]*,[ \t]*[A-Za-z_]\w*){0,2}))?)"
    r"[ \t]*\n(?P<prefix>(?:[^\n]*\n)*?)[ \t]*(?P<helper>linux_syscall[0-3])[ \t]+(?P<operands>[^\n]+)\n[ \t]*\.endm[ \t]*"
)
SYSCALL_NUMBER = r"\$(?:[A-Za-z_]\w*|[0-9]+|0x[0-9a-fA-F]+)"
SYSCALL_ARGUMENT = re.compile(rf"(?:{SYSCALL_NUMBER}|%[a-z][a-z0-9]*|\\[A-Za-z_]\w*)")


def inline_syscall_wrapper(macro, providers, constants):
    match = SYSCALL_WRAPPER.fullmatch(macro)
    if not match or not (provider := providers.get(match["helper"])):
        return macro
    if any(not LITERAL_INSTRUCTION.fullmatch(line) for line in match["prefix"].splitlines()):
        return macro
    count = int(match["helper"][-1])
    arguments = [part.strip() for part in match["operands"].split(",")]
    parameters = re.split(r"[ \t]*,[ \t]*", match["params"] or "")
    if (len(arguments) != count + 1 or not re.fullmatch(SYSCALL_NUMBER, arguments[0])
            or any(not SYSCALL_ARGUMENT.fullmatch(arg) or arg.startswith("\\") and arg[1:] not in parameters
                   for arg in arguments[1:])):
        return macro
    if any((symbol := CONSTANT_IMMEDIATE.search(" " + arg)) and symbol[1] not in constants for arg in arguments):
        return macro
    registers = ["%rax", "%rdi", "%rsi", "%rdx"][:count + 1]
    template_args = ["nr", *(f"a{i}" for i in range(1, count + 1))]
    declaration = f'.macro {match["helper"]} ' + ", ".join(template_args)
    template = [declaration, *(f"movq \\{arg}, {reg}" for arg, reg in zip(template_args, registers)),
                "syscall", ".endm"]
    if [" ".join(line.split()) for line in provider.decode().splitlines()] != template:
        return macro
    instructions = "".join(f"    movq  {arg}, {reg}\n" for arg, reg in zip(arguments, registers))
    return f'{match["header"]}\n{match["prefix"]}{instructions}    syscall\n.endm'


def inline_branch_wrapper(macro, provider):
    if not provider or tuple(" ".join(line.split()) for line in provider.decode().splitlines()) != BRANCH_TEMPLATE:
        return macro
    match = BRANCH_WRAPPER.fullmatch(macro)
    if not match:
        return macro
    parameters = set(re.split(r"[ \t]*,[ \t]*", match["params"]))
    value_operand = match["value"].strip('"')
    operands = {part[1:] for part in (match["width"], value_operand, match["target"]) if part.startswith("\\")}
    if not operands <= parameters:
        return macro
    values = [part.strip() for part in match["immediates"].split(",")]
    if not all(BRANCH_IMMEDIATE.fullmatch(value) for value in values):
        return macro
    item = next(name for name in ("char", "immediate", "branch_value", "branch_literal") if name not in parameters)
    literals = ", ".join(value[1:] for value in values)
    width = match["width"] + (r"\()" if match["width"].startswith("\\") else "")
    return (f'{match["header"]}\n    .irp {item}, {literals}\n'
            f'        cmp{width}   $\\{item}, {value_operand}\n'
            f'        je     {match["target"]}\n    .endr\n.endm')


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


def exported_macro_source(data, symbol, guard, macro_event, requires=(), *, normalize_constants=True):
    source = data.decode()
    prefix = f".ifndef {guard}\n.equ {guard}, 1\n"
    suffix = "\n.endif\n"
    if not source.startswith(prefix) or not source.endswith(suffix):
        return None
    end = len(prefix)
    equates = {}
    while match := GUARDED_EQUATE.match(source, end):
        if not normalize_constants:
            return None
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


def macro_search_fields(source, symbol, requires, fingerprints):
    if source is None or (exact := fingerprints(source).get(symbol)) is None:
        return {}
    field = "macro_deps" if requires else "macro"
    fields = {f"{field}_sha256": exact}
    if positional := fingerprints(source, ignore_param_names=True).get(symbol):
        fields[f"{field}_params_sha256"] = positional
    return fields
