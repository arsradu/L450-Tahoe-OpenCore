/*
 * SSDT-BATX (L450): fixes the battery state reported to macOS when the battery is full on AC.
 * The ThinkPad EC sets the "discharging" bit (HB0S 0x40) while on AC with 0 current (charge
 * thresholds), so GBST returns state 1 (discharging). SMCBatteryManager then never reports
 * FullyCharged, and macOS keeps re-running its battery gauging routine (GaugingMitigationActions)
 * every 5 minutes, which also wakes the laptop from sleep every 5 minutes.
 * On Darwin only: AC connected + state "discharging" + present rate 0  ->  state 0 (not charging).
 * Requires the config.plist ACPI patch "BAT0._BST to XBST" (Base \_SB.PCI0.LPC.EC.BAT0._BST).
 */
DefinitionBlock ("", "SSDT", 2, "L450", "BATX", 0x00000001)
{
    External (_SB_.PCI0.LPC_.EC__.BAT0, DeviceObj)
    External (_SB_.PCI0.LPC_.EC__.BAT0.XBST, MethodObj)    // 0 Arguments (original _BST)
    External (_SB_.PCI0.LPC_.EC__.AC__._PSR, MethodObj)    // 0 Arguments

    Scope (_SB.PCI0.LPC.EC.BAT0)
    {
        Method (_BST, 0, NotSerialized)  // _BST: Battery Status
        {
            Local0 = XBST ()
            If (_OSI ("Darwin"))
            {
                If (\_SB.PCI0.LPC.EC.AC._PSR ())
                {
                    Local1 = DerefOf (Local0 [Zero])
                    If ((((Local1 & 0x03) == One) && (DerefOf (Local0 [One]) == Zero)))
                    {
                        Local0 [Zero] = (Local1 & 0xFC)
                    }
                }
            }

            Return (Local0)
        }
    }
}
