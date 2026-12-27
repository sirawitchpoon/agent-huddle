# Agent Huddle

A small macOS app that shows every Claude Code session on your Mac in one floating window, and lets you Allow, Deny and answer questions from there. It works with sessions in Claude Desktop, in a terminal and with `claude --bg`. It can also show the sessions of another computer of yours, read over your own ssh, when you turn that on. Only sessions on this Mac are answered. The rest of this page is in Thai; [docs/DESIGN.md](docs/DESIGN.md) explains how it works in English.

<p align="center"><img src="docs/images/strip.png" width="720" alt="The strip: pictures of the sessions grow under the pointer, like the Dock"></p>
<p align="center"><img src="docs/images/panel.png" width="300" alt="The panel: a permission request on top, the working sessions below, plan usage at the foot"></p>

หน้าต่างลอยบน Mac สำหรับดูและตอบทุก session ของ Claude Code ในที่เดียว ทั้งใน Claude Desktop ใน terminal และที่รันด้วย `claude --bg` ถ้าเปิดไว้ จะอ่านห้องจากเครื่องอื่นของคุณผ่าน ssh ของคุณเองด้วย แต่ตอบได้เฉพาะห้องในเครื่องนี้

- เห็นทุกห้องพร้อมงานที่ทำและความคืบหน้า
- กด Allow / Deny และตอบคำถามได้ โดยเห็นคำสั่งเต็มและโฟลเดอร์ที่จะรันก่อนกด
- หน้าตาแบบ Liquid Glass แถบบนขยายไอคอนตามเมาส์เหมือน Dock (macOS 26 ขึ้นไป รุ่นเก่ากว่าใช้พื้นโปร่งแบบเดิม)
- ใส่รูปเองได้ทุกห้องและทุกโปรเจกต์ โลโก้พื้นใสเลือกสีพื้นหลังได้ ไฟล์เดียวใช้แยกหลายห้องด้วยสี
- ตั้งชื่อกับรูปของแอปเองได้
- ดูได้ว่าใช้แพ็กเกจ Claude ไปกี่เปอร์เซ็นต์ (ติดตั้งส่วนเสริมเพิ่ม)
- ปิดแอปเมื่อไรก็ได้ Claude จะกลับไปถามเองตามปกติ

ต้องใช้ macOS 15 ขึ้นไป, Xcode 26 ขึ้นไป, Node.js และ Claude Code

> ทำไว้ใช้เองคนเดียว ไม่เกี่ยวข้องกับ Anthropic แอปนี้อนุมัติคำสั่งบนเครื่องคุณได้ อ่านโค้ดก่อนติดตั้ง

## ติดตั้งและอัปเดต

```bash
scripts/install-app.sh                 # build แล้ววางใน /Applications ตัวเก่าไปถังขยะ
node scripts/install-hook.mjs          # ครั้งแรกเท่านั้น: ดูก่อนว่าจะแก้อะไร ยังไม่เขียน
node scripts/install-hook.mjs --apply  # สำรอง settings.json แล้วเพิ่ม hook
```

ต้องเปิดแอปก่อนใส่ `--apply` เพราะแอปเป็นตัววางโปรแกรม `huddle-hook` ให้ ตอนอัปเดตหรือเปลี่ยนชื่อแอปไม่ต้องแตะ hook อีก

อยากเห็น usage ในหน้าต่าง ให้ติดตั้ง[ส่วนเสริม](mod/README.md)ด้วย ห้องที่เปิดหลังจากนั้นจะส่งตัวเลขให้แอปทุกครั้งที่จบเทิร์น:

```bash
claude plugin install agent-huddle-usage --marketplace sirawitchpoon/agent-huddle
```

## ถอน

```bash
node scripts/install-hook.mjs --uninstall --apply
claude plugin uninstall agent-huddle-usage   # ถ้าเคยติดตั้งส่วนเสริม
```

แล้วลบแอปกับโฟลเดอร์ `~/Library/Application Support/AgentHuddle` ได้เลย ปิดแอปเฉยๆ ก็ปลอดภัย Claude จะถามเองตามปกติ

## ใช้

- **แผงลอย แถบบน หรืออยู่บน menu bar:** สลับด้วยปุ่มมุมขวา หรือคลิกขวาที่ไอคอนบน menu bar
- **อยู่บน menu bar:** คลิกไอคอนเพื่อเปิดแผงใต้ไอคอน คลิกที่อื่นเพื่อปิด ถ้า menu bar เต็มจนไม่เห็นไอคอน เปิดแอปซ้ำอีกครั้งแผงจะขึ้นมา
- **เลือกจอ:** ถ้ามีหลายจอ ล็อกให้แผงหรือแถบอยู่จอเดียวได้ในหน้าตั้งค่า หรือคลิกขวาที่ไอคอนบน menu bar เลือก "แสดงที่จอ" ถอดจอนั้นออกจะย้ายไปจอที่เหลือ เสียบกลับก็กลับไปเอง
- **ซ่อนห้องว่าง:** ปุ่มท้ายแผง ในหน้าตั้งค่า หรือเมนูคลิกขวา จะเหลือเฉพาะห้องที่ทำงานหรือรอคุณ
- **รูปห้องและโปรเจกต์:** คลิกที่รูปของห้องนั้น แล้วเลือกจากคลังหรือลากไฟล์มาวาง ใช้ PNG, JPEG, HEIC หรือ GIF เลือกได้ว่าจะใช้เฉพาะห้องนี้ รวมห้องอื่นในโปรเจกต์ที่ยังไม่มีรูป หรือทุกโปรเจกต์ที่ยังไม่มีรูป
- **สีพื้นหลัง:** ขึ้นให้เลือกเมื่อรูปมีพื้นใส โลโก้สีเดียวจะเปลี่ยนเป็นขาวหรือดำให้เองตามสีพื้น
- **คลังรูป:** คือโฟลเดอร์ `~/Library/Application Support/AgentHuddle/library` วางไฟล์เพิ่มใน Finder ได้เลย คลิกขวาที่รูปในแอปเพื่อลบออกจากคลัง (ย้ายไปถังขยะ) ห้องที่ใช้รูปนั้นอยู่ไม่เปลี่ยน
- **ห้องจากเครื่องอื่น:** เปิดสวิตช์ของเครื่องนั้นท้ายหน้าตั้งค่า รายชื่อมาจาก `~/.ssh/config` และต้อง ssh เข้าได้โดยไม่ถามรหัส ดูได้อย่างเดียว ถ้ามีห้องรอคุณ ให้ตอบใน Claude
- **ห้องควบคุม:** ถ้ามีทีม Claude อยู่บนเครื่องอื่น เห็นทุกทีมในหน้าเดียวว่าใครทำอะไรและใครรอคุณ ตั้งครั้งเดียวตาม[ด้านล่าง](#ห้องควบคุม) แล้วเปิดจากปุ่มบนแผงหรือคลิกขวาที่ไอคอน
- **ตั้งค่า:** คลิกที่ชื่อบนแผง หรือคลิกขวาที่ไอคอน ตั้งชื่อและรูปแอป กับรูปเริ่มต้นของห้องที่ยังไม่มีรูป ชื่อไฟล์ใน Finder เปลี่ยนตอนรัน `scripts/install-app.sh` ครั้งถัดไป
- สีแดงแปลว่ามีห้องรอคุณ

## ห้องควบคุม

<p align="center"><img src="docs/images/room.png" width="720" alt="The control room: teams as constellations around a centre, what waits for you on the left. The names are made up."></p>

แต่ละทีมคือโฟลเดอร์ที่มีไฟล์สมาชิกใน `.claude/agents` หัวหน้าคือห้องที่เปิดในโฟลเดอร์นั้น เพิ่มโฟลเดอร์ทีมหรือไฟล์สมาชิกแล้วขึ้นเอง

คลิกใครก็ได้เพื่อเปิดหน้าทีมของคนนั้น คลิกสมาชิกแล้วดูว่ากำลังทำอะไร ใครสั่ง เริ่มเมื่อไร และผลงานล่าสุดคืออะไร ย้อนได้ 7 วัน คลิกหัวหน้าแล้วเห็นห้องที่เปิดอยู่ ขั้นตอน และปุ่มเปิดใน Claude กด Esc เพื่อกลับ

<p align="center"><img src="docs/images/team.png" width="720" alt="The page of one team: its head in the middle, the members around it, and the card of the selected member on the right. The names are made up."></p>

ปิดแอปก่อน แล้วเปิดไฟล์ `~/Library/Application Support/AgentHuddle/config.json` ถ้ายังไม่มีให้สร้างใหม่ตามนี้ทั้งไฟล์:

```json
{
  "controlRoom": {
    "host": "ชื่อเครื่องใน ~/.ssh/config",
    "root": "~/โฟลเดอร์ที่รวมทุกทีม",
    "names": {
      ".": { "head": "ชื่อคนในห้องกลาง" },
      "โฟลเดอร์ทีม": { "team": "ชื่อทีม", "head": "ชื่อหัวหน้า", "picture": "ชื่อรูป" }
    }
  }
}
```

ถ้ามีไฟล์อยู่แล้ว ให้เพิ่มเฉพาะส่วน `"controlRoom": { … }` ไว้ใน `{ }` ชั้นนอกสุด และใส่ `,` คั่นกับส่วนอื่น `names` ไม่ใส่ก็ได้ โฟลเดอร์ทีมเขียนนับจาก `root` เช่น `"งาน/แอป"`

ถ้าแอปบอกว่าอ่านไฟล์ค่าตั้งไม่ได้ คำสั่งนี้บอกบรรทัดที่ผิด:

```bash
plutil -convert json -o /dev/null ~/Library/"Application Support"/AgentHuddle/config.json
```

รูปวางไว้ใน `~/Library/Application Support/AgentHuddle/people` แอปสร้างโฟลเดอร์นี้ให้เมื่อเปิดหลังตั้งค่าแล้ว ตั้งชื่อไฟล์ตามบรรทัด `name:` ในไฟล์สมาชิก เช่น `code-reviewer.png` ส่วนหัวหน้าใช้ชื่อที่ใส่ใน `picture` ใครไม่มีรูปจะได้กลุ่มดาวที่วาดจากชื่อ แอปอ่านเครื่องนั้นอย่างเดียว ไม่ต้องติดตั้งอะไรเพิ่ม ถ้าต่อไม่ได้จะบอกว่าข้อมูลเก่ากี่นาที

## พัฒนา

```bash
swift test                          # แกน broker และการคลิกในหน้าต่างจริง
node Tests/E2E/run.mjs              # กับ claude ตัวจริงและโมเดลปลอม แยกจากของจริงทั้งหมด
node --test scripts/*.test.mjs      # ตัวติดตั้งแอปและ hook
claude plugin test mod              # ส่วนเสริม usage
.build/debug/AgentHuddleApp --demo  # ข้อมูลตัวอย่าง
.build/debug/AgentHuddleApp --render <โฟลเดอร์>  # ถ่ายภาพทุกหน้าจอ
.build/debug/huddlectl doctor       # อ่านข้อมูลแต่ละแหล่งได้ไหม
.build/debug/huddlectl teams        # ทีมในห้องควบคุม อ่านไม่เกินสองครั้ง
```

## ที่มา

ได้แรงบันดาลใจจาก Agent Huddle ที่ Alex Tsoi โชว์ใน TikTok โค้ดในนี้เขียนใหม่ทั้งหมด
