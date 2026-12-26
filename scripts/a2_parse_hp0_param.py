import xml.etree.ElementTree as ET

tree = ET.parse("$HOME/Xilinx/Vivado/2018.3/data/ip/xilinx/processing_system7_v5_5/component.xml")
root = tree.getroot()

for param in root.iter():
    tag0 = param.tag.split("}")[-1] if "}" in param.tag else param.tag
    if tag0 != "parameter":
        continue
    name = param.get("name", "")
    if "HP0_DATA_WIDTH" in name or "HP0_ID_WIDTH" in name:
        print("PARAM:", name)
        for child in param:
            tag = child.tag.split("}")[-1] if "}" in child.tag else child.tag
            if tag in ("value", "defaultValue", "option", "name", "displayName"):
                txt = (child.text or "").strip()
                print("  ", tag, "=", repr(txt), child.attrib)