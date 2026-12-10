package org.omarchypad.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class SshTargetParserTest {
    @Test
    fun parsesStandardPortsTailscaleAndIpv6Targets() {
        val plain = SshTargetParser.parse("alice@workstation.local")
        assertNotNull(plain)
        assertEquals("alice", plain!!.username)
        assertEquals("workstation.local", plain.hostname)
        assertEquals(22, plain.port)

        val tailscale = SshTargetParser.parse("ssh dev@100.64.12.34:2222")
        assertNotNull(tailscale)
        assertEquals("dev", tailscale!!.username)
        assertEquals("100.64.12.34", tailscale.hostname)
        assertEquals(2222, tailscale.port)

        val flagPort = SshTargetParser.parse("ssh -p 2200 ops@100.100.1.2")
        assertNotNull(flagPort)
        assertEquals("ops", flagPort!!.username)
        assertEquals("100.100.1.2", flagPort.hostname)
        assertEquals(2200, flagPort.port)

        val ipv6 = SshTargetParser.parse("root@[::1]:2222")
        assertNotNull(ipv6)
        assertEquals("root", ipv6!!.username)
        assertEquals("::1", ipv6.hostname)
        assertEquals(2222, ipv6.port)

        val ipv6DefaultPort = SshTargetParser.parse("admin@[fe80::1]")
        assertNotNull(ipv6DefaultPort)
        assertEquals(22, ipv6DefaultPort!!.port)
    }

    @Test
    fun rejectsMalformedOrMaliciousTargets() {
        for (bad in listOf(
            "",
            "ssh",
            "hostonly",
            "@host",
            "user@",
            "user@host:0",
            "user@host:70000",
            "user@host:notaport",
            "ssh -p 99999 user@host",
            "user@host;rm -rf /",
            "user@-oProxyCommand=evil",
            "user@a@b",
            "user@[::1",
        )) {
            assertNull("Expected '$bad' to be rejected", SshTargetParser.parse(bad))
        }
    }
}
