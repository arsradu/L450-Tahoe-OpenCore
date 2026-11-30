/*
 * SSDT-L450-KBRD (L450): EC Fn-keys -> ThinkpadAssistant keycodes via VoodooPS2, plus RMCF.
 * Rev 1 (2026-11-19): added "Synaptics TouchPad" QuietTimeAfterTyping = 0.
 */
DefinitionBlock ("", "SSDT", 2, "L450", "KBRD", 0x00000001)
{
    External (_SB_.PCI0.LPC_.EC__, DeviceObj)
    External (_SB_.PCI0.LPC_.EC__.HKEY, DeviceObj)
    External (_SB_.PCI0.LPC_.EC__.HKEY.MMTS, MethodObj)    // 1 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ14, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ15, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ16, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ64, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ66, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ67, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ68, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ69, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ6A, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.EC__.XQ74, MethodObj)    // 0 Arguments
    External (_SB_.PCI0.LPC_.KBD_, DeviceObj)

    Scope (\_SB.PCI0.LPC.EC)
    {
        Name (LED1, Zero)
        Method (_Q6A, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            If (_OSI ("Darwin"))
            {
                If ((LED1 == Zero))
                {
                    Notify (\_SB.PCI0.LPC.KBD, 0x0136)
                    Notify (\_SB.PCI0.LPC.KBD, 0x036B)
                    Notify (\_SB.PCI0.LPC.KBD, 0x01B6)
                    \_SB.PCI0.LPC.EC.HKEY.MMTS (0x02)
                    LED1 = One
                }
                Else
                {
                    Notify (\_SB.PCI0.LPC.KBD, 0x012A)
                    Notify (\_SB.PCI0.LPC.KBD, 0x036B)
                    Notify (\_SB.PCI0.LPC.KBD, 0x01AA)
                    \_SB.PCI0.LPC.EC.HKEY.MMTS (Zero)
                    LED1 = Zero
                }
            }
            Else
            {
                \_SB.PCI0.LPC.EC.XQ6A ()
            }
        }

        Method (_Q15, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PCI0.LPC.KBD, 0x0405)
            }
            Else
            {
                \_SB.PCI0.LPC.EC.XQ15 ()
            }
        }

        Method (_Q14, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PCI0.LPC.KBD, 0x0406)
            }
            Else
            {
                \_SB.PCI0.LPC.EC.XQ14 ()
            }
        }

        Method (_Q16, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PCI0.LPC.KBD, 0x0367)
            }
            Else
            {
                \_SB.PCI0.LPC.EC.XQ16 ()
            }
        }

        Method (_Q64, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PCI0.LPC.KBD, 0x0368)
            }
            Else
            {
                \_SB.PCI0.LPC.EC.XQ64 ()
            }
        }

        Method (_Q66, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PCI0.LPC.KBD, 0x0369)
            }
            Else
            {
                \_SB.PCI0.LPC.EC.XQ66 ()
            }
        }

        Method (_Q67, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PCI0.LPC.KBD, 0x0137)
                Notify (\_SB.PCI0.LPC.KBD, 0x0139)
                Notify (\_SB.PCI0.LPC.KBD, 0x03B9)
                Notify (\_SB.PCI0.LPC.KBD, 0x03B7)
            }
            Else
            {
                \_SB.PCI0.LPC.EC.XQ67 ()
            }
        }

        Method (_Q68, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PCI0.LPC.KBD, 0x011D)
                Notify (\_SB.PCI0.LPC.KBD, 0x0448)
                Notify (\_SB.PCI0.LPC.KBD, 0x019D)
            }
            Else
            {
                \_SB.PCI0.LPC.EC.XQ68 ()
            }
        }

        Method (_Q69, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PCI0.LPC.KBD, 0x036A)
            }
            Else
            {
                \_SB.PCI0.LPC.EC.XQ69 ()
            }
        }

        Method (_Q74, 0, NotSerialized)  // _Qxx: EC Query, xx=0x00-0xFF
        {
            \_SB.PCI0.LPC.EC.XQ74 ()
            If (_OSI ("Darwin"))
            {
                Notify (\_SB.PCI0.LPC.KBD, 0x012A)
                Notify (\_SB.PCI0.LPC.KBD, 0x0369)
                Notify (\_SB.PCI0.LPC.KBD, 0x01AA)
            }
        }
    }

    Scope (\_SB.PCI0.LPC.KBD)
    {
        If (_OSI ("Darwin"))
        {
            Method (_DSM, 4, NotSerialized)  // _DSM: Device-Specific Method
            {
                If (!Arg2)
                {
                    Return (Buffer (One)
                    {
                         0x03                                             // .
                    })
                }

                Return (Package (0x04)
                {
                    "RM,oem-id", 
                    "LENOVO", 
                    "RM,oem-table-id", 
                    "L450"
                })
            }

            Name (RMCF, Package (0x04)
            {
                "Synaptics TouchPad", 
                Package (0x02)
                {
                    // 0 = touchpad/TrackPoint not ignored after typing (default 500 ms froze the
                    // pointer right after Cmd+C etc.). Raise (in ns, e.g. 150000000) for palm rejection.
                    "QuietTimeAfterTyping", 
                    Zero
                }, 

                "Keyboard", 
                Package (0x0A)
                {
                    "ActionSwipeLeft", 
                    "37 d, 21 d, 21 u, 37 u", 
                    "ActionSwipeRight", 
                    "37 d, 1e d, 1e u, 37 u", 
                    "SleepPressTime", 
                    "1500", 
                    "Swap command and option", 
                    ">n", 
                    "Custom PS2 Map", 
                    Package (0x03)
                    {
                        Package (0x00){}, 
                        "37=e05b", 
                        "e037=64"
                    }
                }
            })
        }
    }
}

