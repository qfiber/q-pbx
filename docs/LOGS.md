# Logs on an outside server

A copy of the logs that nobody with access to the Q-PBX server can change or delete, not even its
root: each line leaves at once for your own log server (rsyslog, syslog-ng, Graylog, Splunk, a SIEM
or a hosted log service that takes syslog).

**Administration > Settings > Logs to an outside server**, or `PATCH /v1/platform-settings`:

| Sent | Setting | Lines |
| --- | --- | --- |
| Call and fax records | `syslog_enabled` | app `qpbx`, message id `call` or `fax`, JSON |
| The audit log: sign-ins, failed ones, every change and who made it | `syslog_audit` | app `qpbx`, message id `audit`, JSON |
| The server's own logs: Q-PBX, Kamailio, FreeSWITCH, SSH sign-ins, `sudo` (the systemd journal) | `syslog_server_logs` | as the service wrote them |

Server, port and transport (`syslog_host`, `syslog_port`, `syslog_transport`: `udp`, `tcp`, `tls`) are
shared. Use TLS: the lines name people and phone numbers. Its certificate must match the server's name;
one from your own authority works with that authority's certificate in `syslog_ca_pem`.

- **Nothing is skipped**: audit entries are read from the database and marked once sent; the server's
  logs wait on disk (up to 1 GB). Both go on where they stopped after an outage or a restart, so a line
  may come twice, never not at all. Call records wait in memory only (1000 lines) and stay in the portal.
- **Turning it off is seen**: that change, and one to another server, is itself sent to the old server
  first. Audit entries made while it is off are sent once it is on again.
- It starts from the moment it is turned on; older entries are not sent.
- UDP has no check at all: lines can be lost without a sign.
- An audit entry over 8 KB is sent without its details (`"changes": {"cut": <size>}`).

## Making the copy immutable

That is the log server's part. It must not share a login, key or management system with Q-PBX. A SIEM
or hosted service usually has it as a retention lock. On your own Debian server with rsyslog, one file a
day that can only grow:

```
# /etc/rsyslog.d/qpbx.conf   (apt install rsyslog rsyslog-openssl)
global(maxMessageSize="64k"
  defaultNetstreamDriverCAFile="/etc/ssl/certs/ca-certificates.crt"
  defaultNetstreamDriverCertFile="/etc/rsyslog.d/cert.pem"
  defaultNetstreamDriverKeyFile="/etc/rsyslog.d/key.pem")
module(load="imtcp" StreamDriver.Name="ossl" StreamDriver.Mode="1" StreamDriver.AuthMode="anon")
template(name="day" type="string" string="/var/log/qpbx/%$year%-%$month%-%$day%.log")
ruleset(name="qpbx") {
  action(type="omfile" dynaFile="day" template="RSYSLOG_SyslogProtocol23Format")
}
input(type="imtcp" port="6514" ruleset="qpbx")
```

Let only the Q-PBX server reach port 6514. `chattr +a /var/log/qpbx/*.log` (from a timer) makes the files
append-only. For a copy that server's root cannot delete either, upload each finished day to S3 storage with
Object Lock in compliance mode.

## Limits

- In a cell the server's own logs are sent by the app servers only; set up forwarding on the others
  yourself. The audit log and the records cover the whole cell.
- nginx's access log files are not sent.
