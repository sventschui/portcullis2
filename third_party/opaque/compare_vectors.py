"""Compare libopaque's built-in test-vector header with RFC 9807 Appendix C.1.1 (Real Test Vector 1).

libopaque's test harness (tests/opaque-testvectors.c) reproduces the values in
src/tests/cfrg_test_vectors.h. If every value there equals the RFC value, the library reproduces
the RFC vector. Usage: compare_vectors.py cfrg_test_vectors.h rfc9807-vector1.json
"""

import json
import re
import sys
from pathlib import Path

RFC_NAMES = {"ke1": "KE1", "ke2": "KE2", "ke3": "KE3"}


def main(header_path: str, vector_path: str) -> int:
    header = Path(header_path).read_text()
    rfc = json.loads(Path(vector_path).read_text())["values"]
    ours: dict[str, str] = {}
    for match in re.finditer(r"const uint8_t (\w+)\[\w+\] = \{([^}]*)\}", header):
        ours[match.group(1)] = "".join(byte[2:] for byte in re.findall(r"0x[0-9a-f]{2}", match.group(2)))
    matched, differing, missing = [], [], []
    for name, value in sorted(ours.items()):
        expected = rfc.get(RFC_NAMES.get(name, name))
        if expected is None:
            missing.append(name)
        elif expected == value:
            matched.append(name)
        else:
            differing.append(name)
    print(f"RFC 9807 vector 1: {len(matched)} values identical, {len(differing)} different")
    if missing:
        print("not in the RFC listing (not compared): " + ", ".join(missing))
    if differing:
        print("DIFFERENT: " + ", ".join(differing))
        return 1
    return 0 if matched else 1


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:3]))
