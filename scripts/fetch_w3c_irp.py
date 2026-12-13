#!/usr/bin/env python3
"""Fetch and convert the official W3C SCXML IRP conformance subset.

Downloads `manifest.xml`, `confEcma.xsl`, and `.txml` test sources from
https://www.w3.org/Voice/2013/scxml-irp/ into a local cache (default:
system tempdir) and converts the principled RSC-supported mandatory subset
into deterministic W3C SCXML `.scxml` files under
`test/fixtures/w3c_irp/`, along with `manifest_subset.json` documenting
every included and excluded test with explicit rationale.
"""

import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import sys
import tempfile
import urllib.request
import xml.etree.ElementTree as ET

IRP_BASE_URL = "https://www.w3.org/Voice/2013/scxml-irp/"
SCXML_NS = "http://www.w3.org/2005/07/scxml"
CONF_NS = "http://www.w3.org/2005/scxml-conformance"

# Register default SCXML namespace so serialized XML has clean unprefixed tags.
ET.register_namespace("", SCXML_NS)

# Explicit category assignment for the principled RSC-supported subset.
CATEGORY_BY_TEST = {
    # Hierarchy & Initial
    "test355": ("hierarchy", "Hierarchy & Initial"),
    "test364": ("hierarchy", "Hierarchy & Initial"),
    "test412": ("hierarchy", "Hierarchy & Initial"),
    "test413": ("hierarchy", "Hierarchy & Initial"),
    "test576": ("hierarchy", "Hierarchy & Initial"),
    # Final & Done Events
    "test372": ("final", "Final & Done"),
    "test416": ("final", "Final & Done"),
    "test417": ("final", "Final & Done"),
    "test570": ("final", "Final & Done"),
    # Entry & Exit Actions
    "test375": ("onentry_onexit", "Entry & Exit"),
    "test377": ("onentry_onexit", "Entry & Exit"),
    "test407": ("onentry_onexit", "Entry & Exit"),
    "test409": ("onentry_onexit", "Entry & Exit"),
    "test411": ("onentry_onexit", "Entry & Exit"),
    # Shallow & Deep History
    "test387": ("history", "History"),
    "test388": ("history", "History"),
    "test580": ("history", "History"),
    # Transitions, LCCA & Preemption
    "test399": ("lcca_transitions", "LCCA & Transitions"),
    "test403a": ("lcca_transitions", "LCCA & Transitions"),
    "test403b": ("lcca_transitions", "LCCA & Transitions"),
    "test403c": ("lcca_transitions", "LCCA & Transitions"),
    "test404": ("lcca_transitions", "LCCA & Transitions"),
    "test405": ("lcca_transitions", "LCCA & Transitions"),
    "test406": ("lcca_transitions", "LCCA & Transitions"),
    "test419": ("lcca_transitions", "LCCA & Transitions"),
    "test421": ("lcca_transitions", "LCCA & Transitions"),
    "test423": ("lcca_transitions", "LCCA & Transitions"),
    "test503": ("lcca_transitions", "LCCA & Transitions"),
    "test504": ("lcca_transitions", "LCCA & Transitions"),
    "test505": ("lcca_transitions", "LCCA & Transitions"),
    "test506": ("lcca_transitions", "LCCA & Transitions"),
    "test533": ("lcca_transitions", "LCCA & Transitions"),
    # Executable Content (<raise>, <if>/<elseif>/<else>)
    "test144": ("exec_content", "Executable Content"),
    "test147": ("exec_content", "Executable Content"),
    "test148": ("exec_content", "Executable Content"),
    "test149": ("exec_content", "Executable Content"),
    "test158": ("exec_content", "Executable Content"),
    # Datamodel & Guards
    "test287": ("datamodel", "Datamodel & In()"),
    "test310": ("datamodel", "Datamodel & In()"),
    "test436": ("datamodel", "Datamodel & In()"),
    "test550": ("datamodel", "Datamodel & In()"),
}

# Explicit exclusion classification for out-of-scope mandatory tests.
EXCLUSION_OVERRIDES = {
    "test551": "inline_data_array: <data> with inline JSON array literal [1,2,3]",
    "test279": "nested_datamodel_statifier: state-scoped <datamodel> without explicit binding='early' omitted by Statifier parser",
    "test579": "nested_datamodel_statifier: state-scoped <datamodel> without explicit binding='early' omitted by Statifier parser",
    "test172": "dynamic_send_eventexpr: <send eventexpr=...> without target=#_internal",
    "test175": "realtime_delay_ordering: compares wall-clock delays (0.5s vs 1s)",
    "test179": "external_undelayed_send: <send> with <content> and no target/delay fires immediately via external queue",
    "test185": "realtime_delay_ordering: compares undelayed <send> arrival against delayed <send>",
    "test189": "external_undelayed_send: tests external vs internal queue separation on untargeted zero-delay <send> (RSC coalesces untargeted sends into internal macrosteps for M5/M7)",
    "test421": "external_undelayed_send: tests external vs internal queue priority using untargeted zero-delay <send> (RSC coalesces untargeted sends for M5/M7)",
    "test423": "external_undelayed_send: tests external vs internal queue priority using untargeted zero-delay <send> (RSC coalesces untargeted sends for M5/M7)",
    "test208": "timer_cancellation: tests runtime <cancel> preventing delayed timer dispatch",
    "test210": "timer_cancellation: tests runtime <cancel sendidexpr=...> preventing delayed timer dispatch",
}


class UnhandledConfConstructError(Exception):
    """Raised when a .txml file contains an unhandled conf:* element or attribute."""


def fetch_url(url: str, dest: str) -> bytes:
    if os.path.exists(dest):
        with open(dest, "rb") as f:
            return f.read()
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    with urllib.request.urlopen(url, timeout=30) as resp:
        data = resp.read()
    with open(dest, "wb") as f:
        f.write(data)
    return data


def qname(ns: str, local: str) -> str:
    return f"{{{ns}}}{local}"


def _regex_cmp(val: str, rhs_prefix: str = "", eq_op: str = "==") -> str:
    m = re.fullmatch(r"\s*([0-9]+)\s*([=<>]=?)\s*(.*)", val)
    if not m:
        raise UnhandledConfConstructError(f"Cannot parse conf comparison value: {val!r}")
    lhs, op, rhs = m.group(1), m.group(2), m.group(3).strip()
    mapped_op = eq_op if op == "=" else op
    return f"Var{lhs}{mapped_op}{rhs_prefix}{rhs}"


def _regex_quote_cmp(val: str) -> str:
    m = re.fullmatch(r"\s*([0-9]+)\s*([=<>]=?)\s*(.*)", val)
    if not m:
        raise UnhandledConfConstructError(f"Cannot parse conf idQuoteVal value: {val!r}")
    lhs, op, rhs = m.group(1), m.group(2), m.group(3)
    mapped_op = "==" if op == "=" else op
    return f"Var{lhs}{mapped_op}'{rhs}'"


def _regex_var_eq(val: str, eq_op: str = "===") -> str:
    m = re.fullmatch(r"\s*([0-9]+)\W+([0-9]+)\s*", val)
    if not m:
        raise UnhandledConfConstructError(f"Cannot parse conf VarEqVar value: {val!r}")
    return f"Var{m.group(1)}{eq_op}Var{m.group(2)}"


def transform_conf_attr(local: str, val: str) -> tuple[str, str]:
    """Convert a single conf:* attribute to standard SCXML attribute (name, value)."""
    if local == "targetpass":
        return ("target", "pass")
    if local == "targetfail":
        return ("target", "fail")
    if local == "datamodel":
        return ("datamodel", "ecmascript")
    if local == "id":
        return ("id", f"Var{val}")
    if local == "name":
        return ("name", f"Var{val}")
    if local == "location":
        return ("location", f"Var{val}")
    if local == "expr":
        return ("expr", val)
    if local == "targetVar":
        return ("targetexpr", f"Var{val}")
    if local == "quoteExpr":
        return ("expr", f"'{val}'")
    if local in ("varExpr", "varChildExpr"):
        return ("expr", f"Var{val}")
    if local == "systemVarExpr":
        return ("expr", val)
    if local == "eventExpr":
        return ("eventexpr", f"Var{val}")
    if local == "targetExpr":
        return ("targetexpr", f"Var{val}")
    if local == "typeExpr":
        return ("typeexpr", f"Var{val}")
    if local == "delayFromVar":
        return ("delayexpr", f"Var{val}")
    if local == "delay":
        return ("delayexpr", f"'{val}s'")
    if local == "idlocation":
        return ("idlocation", f"Var{val}")
    if local == "sendIDExpr":
        return ("sendidexpr", f"Var{val}")
    if local == "idVal":
        return ("cond", _regex_cmp(val, rhs_prefix="", eq_op="=="))
    if local == "varIdVal":
        return ("cond", _regex_cmp(val, rhs_prefix="Var", eq_op="=="))
    if local == "namelistIdVal":
        return ("cond", _regex_cmp(val, rhs_prefix="", eq_op="==="))
    if local == "VarEqVar":
        return ("cond", _regex_var_eq(val, "==="))
    if local == "VarEqVarStruct":
        return ("cond", _regex_var_eq(val, "=="))
    if local == "idQuoteVal":
        return ("cond", _regex_quote_cmp(val))
    if local == "idSomeVal":
        return ("cond", f"Var{val} == 123")
    if local == "eventdataVal":
        return ("cond", f"_event.data == {val}")
    if local == "eventdataSomeVal":
        return ("cond", "_event.data == 123")
    if local == "inState":
        return ("cond", f"In('{val}')")
    if local == "isBound":
        return ("cond", f"Var{val}")
    if local == "noValue":
        return ("cond", f"!Var{val}")
    if local == "true":
        return ("cond", "true")
    if local == "false":
        return ("cond", "false")
    raise UnhandledConfConstructError(f"Unhandled conf attribute: conf:{local}={val!r}")


def transform_element(el: ET.Element) -> ET.Element | str:
    """Recursively transform a .txml Element according to confEcma.xsl."""
    if el.tag.startswith(f"{{{CONF_NS}}}"):
        local = el.tag.split("}", 1)[1]
        if local == "pass":
            fin = ET.Element(qname(SCXML_NS, "final"), {"id": "pass"})
            oe = ET.SubElement(fin, qname(SCXML_NS, "onentry"))
            ET.SubElement(oe, qname(SCXML_NS, "log"), {"label": "Outcome", "expr": "'pass'"})
            return fin
        if local == "fail":
            fin = ET.Element(qname(SCXML_NS, "final"), {"id": "fail"})
            oe = ET.SubElement(fin, qname(SCXML_NS, "onentry"))
            ET.SubElement(oe, qname(SCXML_NS, "log"), {"label": "Outcome", "expr": "'fail'"})
            return fin
        if local == "incrementID":
            vid = el.get("id")
            if vid is None:
                raise UnhandledConfConstructError("conf:incrementID missing @id")
            return ET.Element(
                qname(SCXML_NS, "assign"),
                {"location": f"Var{vid}", "expr": f"Var{vid} + 1"},
            )
        if local in ("concatVars", "sumVars"):
            id1 = el.get("id1")
            id2 = el.get("id2")
            if id1 is None or id2 is None:
                raise UnhandledConfConstructError(f"conf:{local} missing @id1/@id2")
            return ET.Element(
                qname(SCXML_NS, "assign"),
                {"location": f"Var{id1}", "expr": f"Var{id1} + Var{id2}"},
            )
        if local == "contentFoo":
            c = ET.Element(qname(SCXML_NS, "content"))
            c.text = "foo"
            return c
        if local == "someInlineVal":
            return "123"
        if local == "array123":
            return "[1,2,3]"
        if local == "script":
            s = ET.Element(qname(SCXML_NS, "script"))
            s.text = "var Var1 = 1"
            return s
        raise UnhandledConfConstructError(f"Unhandled conf element: conf:{local}")

    # Standard element: copy tag (preserving SCXML namespace) & transform attributes
    new_el = ET.Element(el.tag)
    for k, v in el.attrib.items():
        if k.startswith(f"{{{CONF_NS}}}"):
            local = k.split("}", 1)[1]
            ak, av = transform_conf_attr(local, v)
            new_el.set(ak, av)
        else:
            new_el.set(k, v)

    if el.text:
        new_el.text = el.text

    last_child = None
    for child in el:
        res = transform_element(child)
        if isinstance(res, str):
            if last_child is None:
                new_el.text = (new_el.text or "") + res + (child.tail or "")
            else:
                last_child.tail = (last_child.tail or "") + res + (child.tail or "")
        else:
            if child.tail:
                res.tail = child.tail
            new_el.append(res)
            last_child = res

    return new_el


def convert_txml_to_scxml(txml_bytes: bytes) -> str:
    root = ET.fromstring(txml_bytes)
    out_root = transform_element(root)
    if isinstance(out_root, str):
        raise UnhandledConfConstructError("Root element transformed to string unexpectedly")
    # Ensure no conf:* remains anywhere
    for el in out_root.iter():
        if CONF_NS in el.tag:
            raise UnhandledConfConstructError(f"Residual conf element: {el.tag}")
        for k in el.attrib:
            if CONF_NS in k:
                raise UnhandledConfConstructError(f"Residual conf attribute: {k}")
    if hasattr(ET, "indent"):
        ET.indent(out_root, space="  ")
    xml_body = ET.tostring(out_root, encoding="unicode")
    return '<?xml version="1.0" encoding="UTF-8"?>\n' + xml_body + "\n"


def classify_exclusion(test_id: str, conformance: str, manual: str, deps: list[str], raw_txml: str) -> str | None:
    if conformance != "mandatory":
        return f"conformance_{conformance}: non-mandatory IRP assertion"
    if manual != "false":
        return "manual_test: requires manual/interactive execution"
    if test_id in EXCLUSION_OVERRIDES:
        return EXCLUSION_OVERRIDES[test_id]
    if deps:
        return f"external_dependencies: requires companion files {deps}"

    root = ET.fromstring(raw_txml)
    tags = set()
    conf_tags = set()
    conf_attrs = set()
    attrs_vals = []
    for el in root.iter():
        if el.tag.startswith(f"{{{CONF_NS}}}"):
            conf_tags.add(el.tag.split("}", 1)[1])
        else:
            tags.add(el.tag.split("}", 1)[1])
        for k, v in el.attrib.items():
            if k.startswith(f"{{{CONF_NS}}}"):
                conf_attrs.add(k.split("}", 1)[1])
            else:
                attrs_vals.append((k, v))

    if "invoke" in tags or "finalize" in tags:
        return "invoke_finalize: requires <invoke>/<finalize> child session execution"
    if "foreach" in tags:
        return "foreach_arrays: requires <foreach> and JS arrays"
    if "script" in tags or "script" in conf_tags:
        return "script_tag: requires arbitrary JS <script> execution"
    if any(k == "src" for k, _ in attrs_vals) or any(
        a in conf_attrs for a in ("srcExpr", "scriptGoodSrc", "scriptBadSrc")
    ):
        return "external_src: requires external HTTP/filesystem src loading"
    if any(
        tok in raw_txml
        for tok in (
            "error.",
            "_ioprocessors",
            "_sessionid",
            "_name",
            "invalidLocation",
            "illegalExpr",
            "illegalTarget",
            "unreachableTarget",
            "nonBoolean",
            "unboundVar",
            "systemVar",
            "scxmlEventIOLocation",
            "invalidSessionID",
            "invalidSendType",
            "invalidNamelist",
            "illegalContent",
            "illegalArray",
            "illegalItem",
            "varNonexistentStruct",
        )
    ):
        return "system_errors_or_sysvars: tests runtime error.*, invalid locations, or _ioprocessors/_sessionid/_name"
    if any(
        tok in raw_txml
        for tok in (
            "_event.data.",
            "_event.raw",
            "_event.origin",
            "_event.origintype",
            "_event.invokeid",
            "_event.sendid",
            "_event.type",
            "_event.name",
            "eventName",
            "eventField",
            "eventDataHasField",
            "eventDataParamValue",
            "eventDataFieldValue",
            "eventDataNamelistValue",
            "eventvarVal",
            "emptyEventData",
            "sendToSender",
            "eventFieldsAreBound",
            "eventLanguageMatchesDatamodel",
            "originTypeEq",
        )
    ):
        return "event_object_fields: accesses _event metadata or nested _event.data.* fields outside scalar subset"
    if any(k == "binding" and v == "late" for k, v in attrs_vals):
        return "late_binding: tests binding='late' data initialization"
    if any(k == "target" and ("#_scxml" in v or "#_parent" in v or "#_invoke" in v) for k, v in attrs_vals):
        return "external_ioproc_target: targets external SCXML/parent/invoke I/O processors"
    if any(k == "type" and ("BasicHTTP" in v or "SCXMLEventProcessor" in v or "foo" in v) for k, v in attrs_vals):
        return "external_ioproc_type: tests external SCXML/BasicHTTP Event I/O processors"
    if "donedata" in tags or "param" in tags or any(k == "namelist" for k, _ in attrs_vals) or "namelist" in conf_attrs:
        return "donedata_param_namelist: requires <donedata>/<param>/namelist payload construction"
    if any(a in conf_attrs for a in ("idlocation", "targetExpr", "targetVar", "typeExpr")) or any(
        k in ("idlocation", "targetexpr", "typeexpr") for k, _ in attrs_vals
    ):
        return "dynamic_send_attrs: uses dynamic idlocation/targetexpr/typeexpr"
    return None


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--out-dir",
        default=os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
            "test",
            "fixtures",
            "w3c_irp",
        ),
        help="Output directory for converted .scxml files and manifest_subset.json",
    )
    ap.add_argument(
        "--cache-dir",
        default=os.path.join(tempfile.gettempdir(), "w3c_scxml_irp_cache"),
        help="Cache directory for upstream manifest.xml, confEcma.xsl, and .txml files",
    )
    args = ap.parse_args()

    out_dir = os.path.abspath(args.out_dir)
    cache_dir = os.path.abspath(args.cache_dir)
    os.makedirs(out_dir, exist_ok=True)
    os.makedirs(cache_dir, exist_ok=True)

    manifest_bytes = fetch_url(IRP_BASE_URL + "manifest.xml", os.path.join(cache_dir, "manifest.xml"))
    conf_xsl_bytes = fetch_url(IRP_BASE_URL + "confEcma.xsl", os.path.join(cache_dir, "confEcma.xsl"))

    manifest_root = ET.fromstring(manifest_bytes)

    # Collect all test entries from manifest.xml
    entries = []
    for asrt in manifest_root.findall("assert"):
        assert_id = asrt.get("id")
        specnum = asrt.get("specnum", "")
        specid = asrt.get("specid", "")
        desc_text = " ".join((asrt.text or "").split())
        for test in asrt.findall("test"):
            conformance = test.get("conformance", "")
            manual = test.get("manual", "")
            deps = [d.get("uri") for d in test.findall("dep") if d.get("uri")]
            for st in test.findall("start"):
                uri = st.get("uri")
                if not uri:
                    continue
                test_id = os.path.splitext(os.path.basename(uri))[0]
                entries.append(
                    {
                        "test_id": test_id,
                        "assert_id": assert_id,
                        "specnum": specnum,
                        "specid": specid,
                        "conformance": conformance,
                        "manual": manual,
                        "uri": uri,
                        "deps": deps,
                        "description": desc_text,
                    }
                )

    # Fetch all mandatory non-manual .txml files concurrently for classification
    to_fetch = [e for e in entries if e["conformance"] == "mandatory" and e["manual"] == "false" and e["uri"].endswith(".txml")]

    def _fetch_entry(e):
        dest = os.path.join(cache_dir, e["uri"])
        return e["uri"], fetch_url(IRP_BASE_URL + e["uri"], dest)

    txml_cache: dict[str, bytes] = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
        for uri, data in pool.map(_fetch_entry, to_fetch):
            txml_cache[uri] = data

    included = []
    excluded = []

    # Remove stale .scxml files in out_dir so directory exactly matches manifest_subset.json
    for fn in os.listdir(out_dir):
        if fn.endswith(".scxml"):
            os.remove(os.path.join(out_dir, fn))

    for e in entries:
        tid = e["test_id"]
        if e["uri"] in txml_cache:
            raw_bytes = txml_cache[e["uri"]]
            raw_text = raw_bytes.decode("utf-8", errors="replace")
            excl_reason = classify_exclusion(tid, e["conformance"], e["manual"], e["deps"], raw_text)
        else:
            raw_bytes = b""
            excl_reason = classify_exclusion(tid, e["conformance"], e["manual"], e["deps"], "")

        if excl_reason is not None:
            excluded.append(
                {
                    "test_id": tid,
                    "assert_id": e["assert_id"],
                    "specnum": e["specnum"],
                    "conformance": e["conformance"],
                    "manual": e["manual"],
                    "uri": e["uri"],
                    "reason": excl_reason,
                }
            )
            continue

        # Convert .txml -> .scxml strictly; fail loudly if any conf:* construct is unhandled
        scxml_str = convert_txml_to_scxml(raw_bytes)
        out_name = f"{tid}.scxml"
        out_path = os.path.join(out_dir, out_name)
        with open(out_path, "w", encoding="utf-8") as f:
            f.write(scxml_str)

        cat_key, cat_label = CATEGORY_BY_TEST.get(tid, ("other", "Other"))
        if cat_key == "other":
            raise RuntimeError(f"Included test {tid} missing explicit category assignment")

        included.append(
            {
                "test_id": tid,
                "assert_id": e["assert_id"],
                "specnum": e["specnum"],
                "category": cat_key,
                "category_label": cat_label,
                "uri": e["uri"],
                "scxml_file": out_name,
                "sha256_txml": hashlib.sha256(raw_bytes).hexdigest(),
                "sha256_scxml": hashlib.sha256(scxml_str.encode("utf-8")).hexdigest(),
                "description": e["description"],
            }
        )

    subset_doc = {
        "source_base_url": IRP_BASE_URL,
        "manifest_sha256": hashlib.sha256(manifest_bytes).hexdigest(),
        "conf_ecma_xsl_sha256": hashlib.sha256(conf_xsl_bytes).hexdigest(),
        "total_manifest_tests": len(entries),
        "included_count": len(included),
        "excluded_count": len(excluded),
        "included": included,
        "excluded": excluded,
    }

    manifest_out = os.path.join(out_dir, "manifest_subset.json")
    with open(manifest_out, "w", encoding="utf-8") as f:
        json.dump(subset_doc, f, indent=2)
        f.write("\n")

    print(
        f"W3C SCXML IRP subset written to {out_dir}: "
        f"{len(included)} included, {len(excluded)} excluded (out of {len(entries)} total)."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
