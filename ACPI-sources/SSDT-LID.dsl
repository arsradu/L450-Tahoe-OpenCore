/*
 * SSDT-LID — ThinkPad L450: livrare sigură a evenimentelor de capac pe macOS.
 *
 * În DSDT (EC query 0x2A = deschidere, 0x2B = închidere):
 *   _Q2A/_Q2B trimit Notify(\_SB.LID, 0x80) DOAR dacă, în momentul query-ului,
 *   _LID() citește deja noua stare (EC.HPLD) ȘI \ILNF == 0 ȘI \PLUX == 0.
 *   Dacă HPLD nu s-a stabilizat încă (debounce / reluare din S3 / DarkWake),
 *   query-ul se pierde și macOS rămâne cu AppleClamshellState vechi.
 *
 * Patch: pe Darwin rulăm metoda originală (păstrăm VCMS, MHKQ, GLIS/VLOC),
 * apoi trimitem Notify(LID, 0x80) necondiționat. AppleACPILid recitește
 * _LID și ignoră notificările duplicate (fără schimbare de stare).
 *
 * Necesită în config.plist → ACPI → Patch:
 *   _Q2A to XQ2A   Find 5F513241  Replace 58513241  (TableSignature DSDT)
 *   _Q2B to XQ2B   Find 5F513242  Replace 58513242  (TableSignature DSDT)
 */
DefinitionBlock ("", "SSDT", 2, "L450", "LIDFIX", 0x00000002)
{
    External (_SB_.LID_, DeviceObj)
    External (_SB_.PCI0.LPC_.EC__, DeviceObj)
    External (_SB_.PCI0.LPC_.EC__.XQ2A, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ2B, MethodObj)    // 0 Arguments

    Scope (\_SB.PCI0.LPC.EC)
    {
        Method (_Q2A, 0, NotSerialized)  // lid open
        {
            \_SB.PCI0.LPC.EC.XQ2A ()
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.LID, 0x80)
            }
        }

        Method (_Q2B, 0, NotSerialized)  // lid close
        {
            \_SB.PCI0.LPC.EC.XQ2B ()
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.LID, 0x80)
            }
        }
    }
}
