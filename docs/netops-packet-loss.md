# Packet Loss — Which Sites, and What's On Those Links

## What this answers

Which sites exceed a loss threshold, and what is on those links.

## Requirements

- **Grafana** >=12.0.0
- **Plugin:** Infinity (`yesoreyeram-infinity-datasource`) >=3.0.0
- **Datasource `${DS_PC_ODATA4}`** — DX NetOps PC OData4: Infinity datasource for Performance Center OData4, base URL ending at /pc/odata4/api (e.g. <scheme>://<portal-host>/pc/odata4/api). NetOps Portal's built-in 'NetOps OData for Default Tenant' datasource already has this form.
- **Plugin:** Infinity (`yesoreyeram-infinity-datasource`) >=3.0.0
- **Datasource `${DS_APPNETA}`** — AppNeta: Infinity datasource for the AppNeta REST API, base URL ending at /api (e.g. https://<your-appneta-host>/api), sending your AppNeta API token in an Authorization header. Only Site Health uses it.

## Identity

- uid: `netops-packet-loss`
- file: `dashboards/netops-packet-loss.json`
