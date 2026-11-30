/*
 * SSDT-ALS0 (L450): senzor de lumină fals pentru SMCLightSensor (300 lux).
 * Rev 2: _ALI e din nou o valoare fixă. Polling-ul capacului (\ECMN) a fost scos,
 * fiindcă EC-ul trimite din nou evenimente după wake (ACPI_ENABLE în _WAK, SSDT-PTSWAKTTS rev 14+).
 */
DefinitionBlock ("", "SSDT", 2, "ZPSS", "ALS0", 0x00000002)
{
    Scope (_SB)
    {
        Device (ALS0)
        {
            Name (_HID, "ACPI0008" /* Ambient Light Sensor Device */)  // _HID: Hardware ID
            Name (_CID, "smc-als")  // _CID: Compatible ID
            Name (_ALI, 0x012C)  // _ALI: Ambient Light Illuminance
            Name (_ALR, Package (0x01)  // _ALR: Ambient Light Response
            {
                Package (0x02)
                {
                    0x64,
                    0x012C
                }
            })
            Method (_STA, 0, NotSerialized)  // _STA: Status
            {
                If (_OSI ("Darwin"))
                {
                    Return (0x0F)
                }
                Else
                {
                    Return (Zero)
                }
            }
        }
    }
}
