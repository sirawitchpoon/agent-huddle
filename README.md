# Agent Huddle

A small macOS app that shows every Claude Code session on your Mac in one floating window, and lets you Allow, Deny and answer questions from there. It works with sessions in Claude Desktop, in a terminal and with `claude --bg`. Everything stays on your Mac. The rest of this page is in Thai; [docs/DESIGN.md](docs/DESIGN.md) explains how it works in English.

หน้าต่างลอยบน Mac สำหรับดูและตอบทุก session ของ Claude Code ในที่เดียว ทั้งใน Claude Desktop ใน terminal และที่รันด้วย `claude --bg` ทำงานในเครื่องอย่างเดียว

- เห็นทุกห้องพร้อมงานที่ทำและความคืบหน้า
- กด Allow / Deny และตอบคำถามได้ โดยเห็นคำสั่งเต็มและโฟลเดอร์ที่จะรันก่อนกด
- ใส่รูปเองได้ทุกโปรเจกต์ และตั้งชื่อกับรูปของแอปเองได้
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

## ถอน

```bash
node scripts/install-hook.mjs --uninstall --apply
```

แล้วลบแอปกับโฟลเดอร์ `~/Library/Application Support/AgentHuddle` ได้เลย ปิดแอปเฉยๆ ก็ปลอดภัย Claude จะถามเองตามปกติ

## ใช้

- **แผงลอย แถบบน หรืออยู่บน menu bar:** สลับด้วยปุ่มมุมขวา หรือคลิกขวาที่ไอคอนบน menu bar
- **อยู่บน menu bar:** คลิกไอคอนเพื่อเปิดแผงใต้ไอคอน คลิกที่อื่นเพื่อปิด ถ้า menu bar เต็มจนไม่เห็นไอคอน เปิดแอปซ้ำอีกครั้งแผงจะขึ้นมา
- **รูปโปรเจกต์:** คลิกที่รูปของห้องนั้น ใช้ PNG, JPEG, HEIC หรือ GIF
- **ชื่อและรูปแอป:** คลิกที่ชื่อบนแผง หรือคลิกขวาที่ไอคอน ชื่อไฟล์ใน Finder เปลี่ยนตอนรัน `scripts/install-app.sh` ครั้งถัดไป
- สีแดงแปลว่ามีห้องรอคุณ

## พัฒนา

```bash
swift test                          # แกน broker และการคลิกในหน้าต่างจริง
node Tests/E2E/run.mjs              # กับ claude ตัวจริงและโมเดลปลอม แยกจากของจริงทั้งหมด
node --test scripts/*.test.mjs      # ตัวติดตั้งแอปและ hook
.build/debug/AgentHuddleApp --demo  # ข้อมูลตัวอย่าง
.build/debug/huddlectl doctor       # อ่านข้อมูลแต่ละแหล่งได้ไหม
```

## ที่มา

ได้แรงบันดาลใจจาก Agent Huddle ที่ Alex Tsoi โชว์ใน TikTok โค้ดในนี้เขียนใหม่ทั้งหมด
