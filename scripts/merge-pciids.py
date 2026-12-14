"""Merge missing entries from an upstream pci.ids into a local pci.ids.

Inserts device IDs missing locally into their existing vendor block (sorted
by device ID); vendors absent locally are appended before the pci.ids class
section with all their upstream devices. Idempotent: re-running adds nothing.

Run at image build time so rocm-smi / lspci can resolve GPU names that
postdate the distro's pci.ids snapshot (e.g. AMD AI PRO R9700 = 1002:7551,
absent from Debian trixie's hwdata). Without this, rocm-smi falls back to
printing the raw device ID ('0x7551') in BetterBench's GPU report field.

Usage: merge-pciids.py <local-pci.ids> <upstream-pci.ids>
"""
import sys


def parse(path):
    """Return (vendors, devices): vendor->name and (vendor,dev)->name.

    Stops at the pci.ids CLASS section (first line starting with 'C '),
    which uses a different syntax and would otherwise be misread as vendor 'C'.
    """
    vendors, devices = {}, {}
    cur_v = None
    for line in open(path, encoding="utf-8", errors="replace"):
        line = line.rstrip("\n")
        if not line or line.startswith("#"):
            continue
        if not line[0].isspace():
            vid, _, vname = line.partition("  ")
            vid = vid.strip()
            if vid == "C":
                break  # class section: different syntax, stop vendor parsing
            cur_v = vid
            vendors.setdefault(cur_v, vname.strip())
        elif line.startswith("\t\t"):
            continue  # subsystem line
        elif line[0] == "\t":
            did, _, dname = line.strip().partition("  ")
            devices.setdefault((cur_v, did.strip()), dname.strip())
    return vendors, devices


def main(local_path, upstream_path):
    lv, ld = parse(local_path)
    uv, ud = parse(upstream_path)

    missing = {}  # vendor -> {dev: name} for devices absent locally
    for (v, d), name in ud.items():
        if v in lv and (v, d) not in ld:
            missing.setdefault(v, {})[d] = name

    new_vendor_lines = []
    for v, vname in uv.items():
        if v not in lv:
            new_vendor_lines.append(f"{v}  {vname}")
            for (vv, dd), dname in ud.items():
                if vv == v:
                    new_vendor_lines.append(f"\t{dd}  {dname}")

    if not missing and not new_vendor_lines:
        print("pci.ids: nothing to add")
        return

    out = []
    inserted = 0
    cur_v = None
    for line in open(local_path, encoding="utf-8", errors="replace"):
        line = line.rstrip("\n")
        if not line or line.startswith("#"):
            out.append(line)  # comments/blank: pass through, don't change vendor
            continue
        if not line[0].isspace():
            # New vendor block: flush previous block's pending inserts first.
            if cur_v in missing and missing[cur_v]:
                for d, n in sorted(missing[cur_v].items()):
                    out.append(f"\t{d}  {n}")
                    inserted += 1
                missing[cur_v] = {}
            cur_v = line.split(" ", 1)[0].strip()
            out.append(line)
            continue
        if cur_v in missing and missing[cur_v]:
            if line.startswith("\t"):
                did = line.strip().split(" ", 1)[0].strip()
                pending = {d: n for d, n in missing[cur_v].items() if d < did}
                for d, n in sorted(pending.items()):
                    out.append(f"\t{d}  {n}")
                    del missing[cur_v][d]
                    inserted += 1
        out.append(line)
    # Flush the final vendor block.
    if cur_v in missing and missing[cur_v]:
        for d, n in sorted(missing[cur_v].items()):
            out.append(f"\t{d}  {n}")
            inserted += 1
        missing[cur_v] = {}

    # Write back. New vendor blocks must go BEFORE the pci.ids class section
    # (first line starting with 'C '), otherwise parse() (which stops there)
    # won't see them on the next run and they'd be re-appended (non-idempotent).
    class_idx = next((i for i, l in enumerate(out) if l.startswith("C ")), len(out))
    with open(local_path, "w", encoding="utf-8") as f:
        f.write("\n".join(out[:class_idx]) + "\n")
        for line in new_vendor_lines:
            f.write(line + "\n")
        f.write("\n".join(out[class_idx:]) + "\n")

    n_new_vendors = sum(1 for l in new_vendor_lines if not l.startswith("\t"))
    print(f"pci.ids: inserted {inserted} device entries into existing vendor "
          f"blocks, appended {len(new_vendor_lines)} lines for {n_new_vendors} unknown vendors")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])