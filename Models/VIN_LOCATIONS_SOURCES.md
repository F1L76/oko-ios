# VIN location guide: sources and scope

`vin_locations.json` contains an entry for every one of the 1,147 unique
`make_model_labels.txt` labels. The ML label has no model year, generation, or
sales market, so most entries intentionally give general search points and ask
the inspector to confirm the exact stamping in the matching owner's manual.
They must not be presented as a verified, model-specific location.

## General locations

- AAMVA, *Vehicle / Hull ID Number*: lists common VIN locations including the
  dashboard visible through the windshield, door jamb, trunk under the spare,
  rear wheel well, frame, and engine block:
  <https://www.aamva.org/d20trafficrecordssystemsdatadictionaryjson/24789.htm>
- The exact position can vary by manufacturer and vehicle; use the owner's
  manual for the actual year, generation, and market.

## Model-specific manual references currently verified

- LADA Vesta: the 2020 and 2021 manuals place the vehicle identification plate
  on the lower right body pillar near the sill:
  <https://static.lada.ru/files/manuals/lada_vesta_re_26_02_2020.pdf>
  <https://static.lada.ru/files/manuals/lada_vesta_re_19_04_2021.pdf>
- Hyundai Tucson (2025, Global manual): stamped VIN under the front right seat
  access flap; the dashboard plate is visible through the windshield. This is
  explicitly limited to that manual's year/market and is not generalized to
  other Tucson generations:
  <https://ownersmanual.hyundai.com/full_webhelp/NX4/2025/en_GN/id1e1c31cbb6a.html>
- LADA XRAY (2017/2018 manuals): stamped VIN under the front passenger seat,
  accessed by sliding out the floor storage tray; the identification plate is
  on the lower right pillar near the sill:
  <https://static.lada.ru/files/manuals/lada_xray_re_06_11_2018.pdf>
  <https://static.lada.ru/files/manuals/lada_xray_re_20-01-2017.pdf>

When a model-specific manual has not been verified, the app displays the
general locations and identifies AAMVA as the source. Add specific locations
only alongside a source for the matching model year/generation/market.
