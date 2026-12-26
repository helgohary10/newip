# newip

**Get a new public IP from your own provider, from the Mac terminal.** No VPN, no proxy, no clicking through router pages.

```
git clone https://github.com/helgohary10/newip
cd newip
swift run newip --check   # only looks, changes nothing
swift run newip
```

macOS 13 or later, with Swift (`xcode-select --install`). No dependencies.

## Why this is harder than it looks

Many routers answer UPnP `ForceTermination` with a cheerful "OK" and then stay connected. So `newip` never trusts the answer: it watches the connection, and only reports a new address when it has really seen one.

## Which routers

| Router | How | Password |
|---|---|---|
| Anything that honours UPnP | disconnect and reconnect | no |
| Huawei home routers | its own page | yes |
| TP-Link Archer VR / MR, TD | its own page | yes |
| ZTE ZXHN H and F | restart from its page | yes |
| Everything else | `--by-hand`: you unplug it, `newip` watches | no |

The router code is tested against pretend routers (`swift run newip-tests`). Firmware differs a lot, so if yours fails, [open an issue](https://github.com/helgohary10/newip/issues) with the model and what was printed. Never paste your password or public IP.

## Careful

- It cuts the internet for everyone at home for a few minutes.
- Use it only on a router that is yours to manage.
- Your provider chooses the address. It can be the same one, and behind CGNAT it will not be yours alone.
- The password goes to your router only and is not saved. Many routers have only plain HTTP, so it is as safe as your home network.
- To learn your public address, it asks `https://1.1.1.1/cdn-cgi/trace`.

## Thanks

ZTE page details were learned with help from [cracken7/router-control](https://github.com/cracken7/router-control), [Ahmedfahmy8308/ZTE](https://github.com/Ahmedfahmy8308/ZTE) and [alsd4git/h388x-cli](https://github.com/alsd4git/h388x-cli).

---

Made by [MacDeck](https://macdeck.org), a Mac app where this is one button.
