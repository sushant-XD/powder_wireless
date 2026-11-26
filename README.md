# Indoor OTA: COTS UE, sniffer, X310 gNB + Open5GS

n78 20 MHz TDD (3430–3450 MHz, ARFCN 629334). Autostart is off.

| Client id | Default hardware | Role |
|---|---|---|
| `ue` | `ota-nuc1` (Quectel) | COTS UE; `boot.sh ue rtue` for srsUE on the B210 |
| `sniffer` | `ota-nuc2` B210 | sni5gect |
| `gnb` | d740 | Open5GS + srsRAN |
| `gnb-sdr` | `ota-x310-1` | X310 (power-cycle this row on FPGA mismatch) |

Reserve two NUCs, `ota-x310-1`, a d740, and that spectrum. If `ota-nuc1`/`ota-nuc2` are busy, set `ue_node` / `sniffer_node` at instantiate.

After List View **Startup is Finished**:

```bash
# gnb compute
sudo COMPOSE_BAKE=false /local/repository/boot.sh gnb
sudo docker logs -f srsran_gnb

# sniffer NUC
sudo /local/repository/boot.sh sniffer
sudo docker logs -f sni5gect_b210

# UE NUC
sudo /local/repository/boot.sh ue
sudo tail -f /tmp/cots-ue.log
```

COTS: `configs/cots-ue.env`. Subscribers: `configs/subscriber_db.csv`.
