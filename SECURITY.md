# Security

## Reporting a vulnerability

Please do not open a public issue for a security flaw. Report it privately on GitHub: the
repository's **Security** tab, then **Report a vulnerability**. Only the maintainers see the
report.

Say what is affected (component and version or commit), how to reproduce it, and what an
attacker gains. We confirm receipt within 3 working days, keep you informed while we fix it,
and credit you in the advisory unless you prefer otherwise.

## Supported versions

Fixes go into the latest release. Q-PBX is not yet at 1.0; until then only the newest
pre-release is supported.

## Components we ship from others

We build FreeSWITCH from source and check its published security advisories daily
(`scripts/check_freeswitch.sh`); a fix is applied the day it is published. A flaw in
FreeSWITCH, Kamailio or another upstream project should also be reported to that project.
