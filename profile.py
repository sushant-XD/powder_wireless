"""
Indoor OTA: Quectel COTS UE + sni5gect on B210 NUCs, srsRAN gNB + Open5GS
on ota-x310-1 (10GbE compute). n78 20 MHz TDD, 3430-3450 MHz.

Reserve two indoor NUCs, ota-x310-1, a d740, and that spectrum. The gNB
is not a USB B210; SSH to client id "gnb", power-cycle "gnb-sdr" on FPGA
mismatch. Autostart is off.

    sudo /local/repository/boot.sh gnb      # on gnb compute
    sudo /local/repository/boot.sh sniffer  # on sniffer NUC
    sudo /local/repository/boot.sh ue       # Quectel; add rtue for srsUE
"""

import geni.portal as portal
import geni.rspec.pg as rspec
import geni.rspec.emulab as emulab
import geni.rspec.emulab.spectrum as spectrum

pc = portal.Context()

pc.defineParameter(
    "autostart",
    "Start roles at boot. Leave false and run boot.sh after Startup is Finished.",
    portal.ParameterType.BOOLEAN,
    False,
)
pc.defineParameter(
    "ue_type",
    "UE on the NUC. cots = Quectel. rtue = srsUE on the B210 (no n78 attach).",
    portal.ParameterType.STRING,
    "cots",
    legalValues=[
        ("cots", "Quectel COTS UE"),
        ("rtue", "srsUE on the B210"),
    ],
)
pc.defineParameter(
    "ue_node",
    "Indoor OTA NUC for the UE (Quectel + B210).",
    portal.ParameterType.STRING,
    "ota-nuc1",
)
pc.defineParameter(
    "sniffer_node",
    "Indoor OTA NUC for the sni5gect sniffer.",
    portal.ParameterType.STRING,
    "ota-nuc2",
)
pc.defineParameter(
    "gnb_radio",
    "Indoor OTA X310 for the gNB.",
    portal.ParameterType.STRING,
    "ota-x310-1",
)
pc.defineParameter(
    "gnb_compute_type",
    "10GbE compute paired with the X310.",
    portal.ParameterType.STRING,
    "d740",
)
pc.defineParameter(
    "disk_image",
    "Disk image for the NUCs and the gNB compute node.",
    portal.ParameterType.IMAGE,
    "urn:publicid:IDN+emulab.net+image+emulab-ops//UBUNTU24-64-STD",
)

params = pc.bindParameters()
request = pc.makeRequestRSpec()

# 20 MHz n78. Official srs-indoor-ota uses 3410-3450 for 40 MHz; stay inside 3430-3450.
request.requestSpectrum(3430.0, 3450.0, 0)

EMULAB = "urn:publicid:IDN+emulab.net+authority+cm"


def boot_command(role):
    if not params.autostart:
        return "sudo /local/repository/boot.sh install"
    if role == "ue":
        return "sudo /local/repository/boot.sh ue %s" % params.ue_type
    return "sudo /local/repository/boot.sh %s" % role


def add_b210_nuc(client_id, component_id, role):
    node = request.RawPC(client_id)
    node.component_id = component_id
    node.component_manager_id = EMULAB
    node.hardware_type = "nuc8559"
    node.disk_image = params.disk_image
    node.addService(rspec.Execute(shell="/bin/bash", command=boot_command(role)))
    return node


def add_x310_gnb(radio_id, compute_type):
    radio_link = request.Link("gnb-sdr-link")
    radio_link.bandwidth = 10 * 1000 * 1000
    radio_link.setJumboFrames()

    node = request.RawPC("gnb")
    node.hardware_type = compute_type
    node.disk_image = params.disk_image
    node.component_manager_id = EMULAB
    usrp_if = node.addInterface("usrp_if")
    usrp_if.addAddress(rspec.IPv4Address("192.168.40.1", "255.255.255.0"))
    radio_link.addInterface(usrp_if)
    node.addService(rspec.Execute(shell="/bin/bash", command=boot_command("gnb")))

    radio = request.RawPC("gnb-sdr")
    radio.component_id = radio_id
    radio.component_manager_id = EMULAB
    radio_link.addNode(radio)
    return node, radio


add_b210_nuc("ue", params.ue_node, "ue")
add_b210_nuc("sniffer", params.sniffer_node, "sniffer")
add_x310_gnb(params.gnb_radio, params.gnb_compute_type)

pc.printRequestRSpec()
