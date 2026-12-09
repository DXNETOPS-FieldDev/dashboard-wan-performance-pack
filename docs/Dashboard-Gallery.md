# Dashboard Gallery — WAN Performance Pack

Every dashboard in this pack, as it renders. Linked from the table in [`README.md`](../README.md).

<a id="netops-site-health"></a>
## Site Health — Down or Slow?

![Site Health — Down or Slow? screenshot](screenshots/netops-site-health.png)

"Is this site down, or just slow?" on one page, behind a Site dropdown listing the estate's groups live. Portable: the AppNeta org and monitoring point are listed live too. Shown with Miami selected.

**Answers:** Is this site down, or just slow? One page, a Site dropdown over every measured site

`netops-site-health` · folder *WAN Performance (Pack)* · [dashboard JSON](../dashboards/netops-site-health.json) · [guide](netops-site-health.md)

---

<a id="netops-packet-loss"></a>
## Packet Loss — Which Sites, and What's On Those Links

![Packet Loss — Which Sites, and What's On Those Links screenshot](screenshots/netops-packet-loss.png)

Which sites exceed a loss threshold, and what traffic is on those links. Portable: names are looked up live, and the flow drill-down follows Group and the threshold.

**Answers:** Which sites exceed a loss threshold, and what is on those links

`netops-packet-loss` · folder *Sites* · [dashboard JSON](../dashboards/netops-packet-loss.json) · [guide](netops-packet-loss.md)

---

<a id="netops-topn-bandwidth"></a>
## Device Summary

![Device Summary screenshot](screenshots/netops-topn-bandwidth.png)

Replica of a client screenshot — device counts, availability, and worst performers. N selectable 5/10/20, group filter, Auto resolution. Portable: device names and types are looked up live.

**Answers:** Device Summary: top-N device bandwidth with a group filter (client screenshot replica)

`netops-topn-bandwidth` · folder *Devices* · [dashboard JSON](../dashboards/netops-topn-bandwidth.json) · [guide](netops-topn-bandwidth.md)

---

<a id="netops-device-sdwan"></a>
## Device Deep Dive — SD-WAN Routers

![Device Deep Dive — SD-WAN Routers screenshot](screenshots/netops-device-sdwan.png)

Everything on any device holding SD-WAN tunnels behind a live Device dropdown — identity, CPU/memory/disk, interfaces, tunnel overlay, and traffic. Portable: every row is built, and tunnel peers and names are read live from the tunnel inventory.

**Answers:** Everything on any device holding SD-WAN tunnels, through a live Device dropdown

`netops-device-sdwan` · folder *Devices* · [dashboard JSON](../dashboards/netops-device-sdwan.json) · [guide](netops-device-sdwan.md)

---
