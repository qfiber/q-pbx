"""The check for operating system updates (ansible/roles/os_updates/files/qpbx-os-updates): its rules."""
import importlib.machinery
import importlib.util
import pathlib
import sys

sys.dont_write_bytecode = True
path = pathlib.Path(__file__).parents[2] / "ansible/roles/os_updates/files/qpbx-os-updates"
loader = importlib.machinery.SourceFileLoader("os_updates", str(path))
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("os_updates", loader))
loader.exec_module(m)

old, new = "6.12.48+deb13-amd64", "6.12.122+deb13-amd64"
assert m.newer_kernel(old, [old, new]) == new
assert m.newer_kernel(new, [old, new]) is None
assert m.newer_kernel(old, [old, "6.12.122+deb13-cloud-amd64"]) is None  # another flavour
assert m.newer_kernel("6.1.0-9-amd64", ["6.1.0-30-amd64"]) == "6.1.0-30-amd64"
assert m.newer_kernel("7.3.8-300.fc45.x86_64", []) is None

maps = """7f00-7f01 r-xp 00000000 fe:01 1234                       /usr/lib/x86_64-linux-gnu/libssl.so.3 (deleted)
7f02-7f03 r-xp 00000000 fe:01 1235                       /usr/lib/x86_64-linux-gnu/libc.so.6
7f04-7f05 rw-s 00000000 00:01 99                         /dev/shm/x.so (deleted)
"""
assert m.replaced_libraries(maps) == {"/usr/lib/x86_64-linux-gnu/libssl.so.3"}
print("OK")
