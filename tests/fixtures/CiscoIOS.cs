using System;
using System.Collections.Concurrent;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Threading;
public sealed class CiscoIOSFixture : IDisposable {
    private readonly NamedPipeServerStream server;
    private readonly Thread thread;
    private volatile bool stopping;
    private bool enabled, filename;
    private string mode = "";
    public readonly string Name;
    public readonly ConcurrentQueue<string> Commands = new ConcurrentQueue<string>();
    public string Hostname = "Router", RejectCommand = "", DropPeer = "";
    public string FirstMac = "0015.5d01.0101";
    public string FirstAddress = "";
    public bool AuthRequired, Silent, WrongStartup, NoSaveAck, Saved, PendingDifference, RoutingDisabled;
    public CiscoIOSFixture(string name) {
        Name = name;
        server = new NamedPipeServerStream(name, PipeDirection.InOut, 1,
            PipeTransmissionMode.Byte, PipeOptions.Asynchronous);
        thread = new Thread(Run) { IsBackground = true };
        thread.Start();
    }
    private string Prompt {
        get { return Hostname + (mode == "" ? (enabled ? "#" : ">") : "(" + mode + ")#"); }
    }
    private void Write(string text) {
        byte[] bytes = Encoding.ASCII.GetBytes(text);
        int split = Math.Max(1, bytes.Length - 3);
        server.Write(bytes, 0, split);
        server.Flush();
        Thread.Sleep(2);
        if (split < bytes.Length) server.Write(bytes, split, bytes.Length - split);
        server.Flush();
    }
    private string Interface(string id, bool startup) {
        string ip = id == "GigabitEthernet1" ? "192.168.0.1" : "172.16.0.1";
        string mask = id == "GigabitEthernet1" ? "255.255.255.0" :
            (startup && WrongStartup ? "255.255.255.0" : "255.255.0.0");
        string address = id == "GigabitEthernet1" && FirstAddress != "" ? FirstAddress : ip + " " + mask;
        return "interface " + id + "\r\n ip address " + address + "\r\n no shutdown\r\n!";
    }
    private string FullConfiguration(bool startup) {
        string header = startup ? "Using 999 out of 99999 bytes\r\n" : "Building configuration...\r\nCurrent configuration : 999 bytes\r\n";
        string pending = PendingDifference && !startup ? "logging buffered 9999\r\n" : "";
        return header + "! different generated header\r\nversion 16.3\r\nhostname " + Hostname + "\r\n" + pending +
            Interface("GigabitEthernet1", startup) + "\r\n" + Interface("GigabitEthernet2", startup) + "\r\nend";
    }
    private void Handle(string command) {
        Commands.Enqueue(command);
        if (Silent) return;
        if (AuthRequired) { Write("\r\nPassword: "); return; }
        if (filename && command == "") {
            filename = false;
            Saved = true;
            Write("\r\nBuilding configuration...\r\n" + (NoSaveAck ? "" : "[OK]\r\n") + Prompt);
            return;
        }
        if (command == "") { Write("\x1b[0m\r\n" + Prompt); return; }
        string body = "";
        if (command == RejectCommand) body = "% Invalid input detected at '^' marker.";
        else if (command == "enable") enabled = true;
        else if (command == "terminal length 0" || command == "terminal width 511") {}
        else if (command == "configure terminal") mode = "config";
        else if (command == "hostname CSR1") Hostname = "CSR1";
        else if (command == "ip routing") {}
        else if (command == "interface GigabitEthernet1" || command == "interface GigabitEthernet2") mode = "config-if";
        else if (command == "ip address 192.168.0.1 255.255.255.0" ||
                 command == "ip address 172.16.0.1 255.255.0.0" || command == "no shutdown") {}
        else if (command == "exit") mode = "config";
        else if (command == "end") mode = "";
        else if (command == "copy running-config startup-config") {
            filename = true;
            Write(command + "\r\nDestination filename [startup-config]? ");
            return;
        }
        else if (command == "show interfaces GigabitEthernet1")
            body = "GigabitEthernet1 is up, line protocol is up\r\n  Hardware is CSR vNIC, address is " + FirstMac + " (bia " + FirstMac + ")";
        else if (command == "show interfaces GigabitEthernet2")
            body = "GigabitEthernet2 is up, line protocol is up\r\n  Hardware is CSR vNIC, address is 0015.5d02.0202 (bia 0015.5d02.0202)";
        else if (command == "show running-config") body = FullConfiguration(false);
        else if (command == "show startup-config") body = FullConfiguration(true);
        else if (command == "show running-config | include ^no ip routing" ||
                 command == "show startup-config | include ^no ip routing") body = RoutingDisabled ? "no ip routing" : "";
        else if (command == "show running-config | include ^hostname" ||
                 command == "show startup-config | include ^hostname") body = "hostname " + Hostname;
        else if (command == "show running-config interface GigabitEthernet1") body = Interface("GigabitEthernet1", false);
        else if (command == "show running-config interface GigabitEthernet2") body = Interface("GigabitEthernet2", false);
        else if (command == "show startup-config | section ^interface GigabitEthernet1$") body = Interface("GigabitEthernet1", true);
        else if (command == "show startup-config | section ^interface GigabitEthernet2$") body = Interface("GigabitEthernet2", true);
        else if (command == "show ip interface brief") body =
            "Interface IP-Address OK? Method Status Protocol\r\n" +
            "GigabitEthernet1 192.168.0.1 YES manual up up\r\nGigabitEthernet2 172.16.0.1 YES manual up up";
        else if (command == "show ip route connected") body =
            "C 192.168.0.0/24 is directly connected, GigabitEthernet1\r\nC 172.16.0.0/16 is directly connected, GigabitEthernet2";
        else if (command.StartsWith("ping ")) body = command.StartsWith("ping " + DropPeer + " ") && DropPeer != "" ?
            "!. \r\nSuccess rate is 50 percent (1/2)" : "!!\r\nSuccess rate is 100 percent (2/2)";
        else body = "% Invalid input detected at '^' marker.";
        Write(command + "\r\n" + body + "\r\n" + Prompt);
    }
    private void Run() {
        try {
            server.WaitForConnection();
            var line = new StringBuilder();
            while (!stopping) {
                int value = server.ReadByte();
                if (value < 0) break;
                if (value == 13) { Handle(line.ToString()); line.Clear(); }
                else if (value != 10) line.Append((char)value);
            }
        } catch (IOException) {
            if (!stopping) stopping = true;
        } catch (ObjectDisposedException) { stopping = true; }
    }
    public void Dispose() {
        stopping = true;
        server.Dispose();
        thread.Join(1000);
    }
}
