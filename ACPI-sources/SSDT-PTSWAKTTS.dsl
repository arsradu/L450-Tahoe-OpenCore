/*
 * SSDT-PTSWAKTTS (L450) — modificat:
 *  REV 15 (final): după S3, _WAK trimite ACPI_ENABLE (0xF2 pe SMI_CMD 0xB2, din FADT). Fără asta BIOS-ul
 *    lasă EC-ul în modul SMI după wake și nu mai vin evenimente (capac, taste) până la reboot.
 *    Polling-ul capacului din rev 10-14 (ECMN/AWAK/LLID, apelat din SSDT-ALS0) a fost scos.
 *  Istoric:
 *  - _WAK: Notify(\_SB.LID, 0x80) se trimite DUPĂ ZWAK (originalul) și după S3 și S4.
 *  - _TTS: calea \_SB.PCI0.LPC.EC._LED corectată (blocul rămâne inactiv pe L450).
 *  - Rev 10: workaround pentru EC-ul care, după ORICE wake din S3, nu mai generează
 *    evenimente SCI (capac _Q2A/_Q2B, F5/F6 _Q14/_Q15) până la reboot.
 *    Diagnosticul rev 4-9 a exclus: GPE 0x25 EN/STS, SCI_EN, IRQ 9 (butonul de power merge),
 *    HCMU/EVNT, configurația GPIO 37, status EC (BURST/SMI_EVT sunt setate și înainte de sleep).
 *    Soluția: după wake, ECMN (apelat de ~3 ori/s din \_SB.ALS0._ALI, SSDT-ALS0) citește
 *    capacul din EC (HPLD) și, la schimbare, rulează exact query-ul pe care l-ar fi rulat
 *    EC-ul (_Q2A deschis / _Q2B închis, din SSDT-LID, care fac și Notify(LID)).
 *    Înainte de primul sleep după boot evenimentele merg normal, deci polling-ul e oprit.
 *    Rev 13: scoase stub-urile WKFL/ECFX (wrapper-ul _LID din SSDT-LID nu mai există).
 *    Rev 14: ACPI_ENABLE în _WAK (cauza reală, confirmat 2026-11-18).
 * Necesită rename-urile _PTS→ZPTS și _WAK→ZWAK din config.plist, plus SSDT-LID.
 */
DefinitionBlock ("", "SSDT", 2, "KenDxD", "PTWK", 0x0000000F)
{
    External (_SB_.LID_, DeviceObj)
    External (_SB_.PCI0, DeviceObj)
    External (_SB_.PCI0.LPC_, DeviceObj)
    External (_SB_.PCI0.LPC_.EC__, DeviceObj)
    External (_SB_.PCI0.LPC_.EC__._LED, IntObj)
    External (_SB_.PCI0.LPC_.EC__.HKEY.MMTS, MethodObj)    // 1 Arguments
    External (_SB_.PCI0.XHCI.PMEE, FieldUnitObj)
    External (ZPTS, MethodObj)    // 1 Arguments
    External (ZWAK, MethodObj)    // 1 Arguments

    Scope (_SB)
    {
        Device (PCI9)
        {
            Name (_ADR, Zero)  // _ADR: Address
            Name (FNOK, Zero)
            Name (MODE, Zero)
            Name (TPTS, Zero)
            Name (TWAK, Zero)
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

    Scope (\_SB.PCI0.LPC.EC)
    {
        OperationRegion (WRAM, EmbeddedControl, Zero, 0x0100)
        Field (WRAM, ByteAcc, NoLock, Preserve)
        {
            Offset (0x36),
            WAC0,   8,
            WAC1,   8
        }

        Method (WACH, 0, NotSerialized)
        {
            Return ((WAC0 | (WAC1 << 0x08)))
        }

    }

    // SMI command port din FADT (SMI_CMD = 0xB2, ACPI_ENABLE = 0xF2)
    OperationRegion (SMIX, SystemIO, 0xB2, One)
    Field (SMIX, ByteAcc, NoLock, Preserve)
    {
        SMIC,   8
    }
    Method (_PTS, 1, NotSerialized)  // _PTS: Prepare To Sleep
    {
        If (_OSI ("Darwin"))
        {
            \_SB.PCI9.TPTS = Arg0
            If ((\_SB.PCI9.FNOK == One))
            {
                Arg0 = 0x03
            }

            If (((0x05 == Arg0) && CondRefOf (\_SB.PCI0.XHCI.PMEE)))
            {
                \_SB.PCI0.XHCI.PMEE = Zero
            }
        }

        ZPTS (Arg0)
    }

    Method (_WAK, 1, NotSerialized)  // _WAK: Wake
    {
        If (_OSI ("Darwin"))
        {
            \_SB.PCI9.TWAK = Arg0
            If ((\_SB.PCI9.FNOK == One))
            {
                \_SB.PCI9.FNOK = Zero
                Arg0 = 0x03
            }

            If (((Arg0 < One) || (Arg0 > 0x05)))
            {
                Arg0 = 0x03
            }
        }

        Local0 = ZWAK (Arg0)
        If (_OSI ("Darwin"))
        {
            If ((0x03 == Arg0))
            {
                SMIC = 0xF2     // ACPI_ENABLE către SMM: EC înapoi în modul SCI
            }

            If (((0x03 == Arg0) || (0x04 == Arg0)))
            {
                Notify (\_SB.LID, 0x80) // Status Change
            }
        }

        Return (Local0)
    }

    Method (_TTS, 1, NotSerialized)  // _TTS: Transition To State
    {
        If (_OSI ("Darwin"))
        {
            If (CondRefOf (\_SB.PCI0.LPC.EC._LED))
            {
                If (((Arg0 == Zero) & (\_SB.PCI0.LPC.EC._LED == One)))
                {
                    \_SB.PCI0.LPC.EC.HKEY.MMTS (0x02)
                }
            }
        }
    }
}
