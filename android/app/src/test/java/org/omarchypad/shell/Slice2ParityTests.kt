package org.omarchypad.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class Slice2ParityTests {
    @Test
    fun agentPairingServerServesPubkeyAndPairOverLiveLoopbackHttp() {
        val latch = CountDownLatch(1)
        var resolved: ResolvedPairedHost? = null
        var receivedPem: String? = null

        val server = AgentPairingServer(
            preferredPort = 0, // ephemeral port in unit tests
            addresses = PairingLocalAddresses(lanIp = "192.168.1.50", tailscaleIp = "100.88.1.10"),
            onHostResolved = { host, pem ->
                resolved = host
                receivedPem = pem
                latch.countDown()
            },
        )
        server.use { srv ->
            val sess = srv.start()
            assertTrue(sess.listenPort > 0)
            assertEquals(6, sess.code.length)
            assertTrue(srv.openSshPublicKey.startsWith("ssh-ed25519 "))

            // Wrong code -> 403
            val badConn = URL("http://127.0.0.1:${sess.listenPort}/pubkey?code=000000").openConnection() as HttpURLConnection
            assertEquals(403, badConn.responseCode)

            // Valid code -> 200 with OpenSSH Ed25519 public key
            val okConn = URL("http://127.0.0.1:${sess.listenPort}/pubkey?code=${sess.code}").openConnection() as HttpURLConnection
            assertEquals(200, okConn.responseCode)
            val pubBody = okConn.inputStream.bufferedReader().readText().trim()
            assertTrue(pubBody.startsWith("ssh-ed25519 "))

            // POST /pair with valid payload -> 200 and prefers Tailscale IP when device has Tailscale
            val pairConn = URL("http://127.0.0.1:${sess.listenPort}/pair").openConnection() as HttpURLConnection
            pairConn.requestMethod = "POST"
            pairConn.doOutput = true
            pairConn.setRequestProperty("Content-Type", "application/json")
            val json = """{"code":"${sess.code}","name":"workstation","hostname":"box.local","lanIp":"192.168.1.99","tailscaleIp":"100.77.2.3","username":"dev","port":22}"""
            pairConn.outputStream.use { it.write(json.toByteArray(Charsets.UTF_8)) }
            assertEquals(200, pairConn.responseCode)

            assertTrue(latch.await(3, TimeUnit.SECONDS))
            assertNotNull(resolved)
            assertEquals("workstation", resolved!!.name)
            assertEquals("100.77.2.3", resolved!!.hostname)
            assertTrue(resolved!!.viaTailscale)
            assertEquals("dev", resolved!!.username)
            assertTrue(receivedPem!!.contains("PRIVATE KEY"))
        }
    }

    @Test
    fun calculatorEngineEvaluatesArithmeticAndPrecedence() {
        assertEquals("42", CalculatorEngine.evaluate("6×7"))
        assertEquals("14", CalculatorEngine.evaluate("2+3×4"))
        assertEquals("20", CalculatorEngine.evaluate("(2+3)×4"))
        assertEquals("2.5", CalculatorEngine.evaluate("5÷2"))
        assertEquals("Error", CalculatorEngine.evaluate("10÷0"))
    }

    @Test
    fun clipboardHistoryDeduplicatesFiltersAndCaps() {
        val store = ClipboardHistoryStore(maxItems = 3)
        store.record("alpha", "Notes")
        store.record("beta", "Calculator")
        store.record("alpha", "Terminal")
        assertEquals(2, store.items.size)
        assertEquals("alpha", store.items.first().text)
        assertEquals("Terminal", store.items.first().source)
        assertEquals(1, store.filtered("calc").size)
        assertEquals("beta", store.filtered("calc").first().text)
    }

    @Test
    fun quickKeysEncoderProducesCsiAndStickyCtrlOptBytes() {
        assertEquals("\u001b[A", String(QuickKeysEncoder.encodeKey("↑", ctrl = false, opt = false)))
        assertEquals("\u001b[1;5A", String(QuickKeysEncoder.encodeKey("↑", ctrl = true, opt = false)))
        assertEquals("\u001b[1;3C", String(QuickKeysEncoder.encodeKey("→", ctrl = false, opt = true)))
        // Sticky CTRL + c -> 0x03 (ETX)
        val ctrlC = QuickKeysEncoder.applyStickyModifiers("c".toByteArray(), ctrl = true, opt = false)
        assertEquals(1, ctrlC.size)
        assertEquals(0x03.toByte(), ctrlC[0])
        // Sticky OPT + b -> ESC b
        val optB = QuickKeysEncoder.applyStickyModifiers("b".toByteArray(), ctrl = false, opt = true)
        assertEquals(2, optB.size)
        assertEquals(0x1B.toByte(), optB[0])
        assertEquals('b'.code.toByte(), optB[1])
    }

    @Test
    fun sftpPathHelperJoinsAndWalksParent() {
        assertEquals("/home/dev/code", SftpPathHelper.join("/home/dev", "code"))
        assertEquals("/home/dev", SftpPathHelper.parent("/home/dev/code"))
        assertEquals("/", SftpPathHelper.parent("/home"))
        assertFalse(AgentPairingProtocol.isTailscaleIpv4("192.168.1.5"))
        assertTrue(AgentPairingProtocol.isTailscaleIpv4("100.64.10.20"))
    }
}
