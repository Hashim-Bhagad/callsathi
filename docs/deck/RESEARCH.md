# How shortlisted iQOO hackathon teams built their decks

Researched Dec 14, 2026 with Firecrawl search and scrape, and Agent Reach. Sources are linked. Reddit and Canva pages could not be read (blocked).

## Previous editions

- **There is no iQOO hackathon before 2026 that we could find.** Searches for "iQOO hackathon 2025" and "2024" only return the **iQOO Hackathon 2026 City Battles**: Bengaluru, Pune, Chennai and Hyderabad, from Aug 29 to Sep 27, 2026, with a 48-hour Grand Finale in Bengaluru on Oct 9 to 11 on the iQOO 15. Reskilll calls it "India's first phone-first AI hackathon series". The Builders Cup is its successor. https://iqoo.reskilll.com/
- **Round 1 of the City Battles was a PPT:** "Submit a PPT of your project idea: problem statement, solution, tech stack, architecture and impact" (iQOO's live Q&A post). Thousands of entries were cut to about 24 teams per city. One Hyderabad team: "Shortlisted among the final 24 teams from over 19,000 teams".
- **Finale scoring:** 75% jury and 25% HackTracker. Jury criteria include "Demo and presentation: a compelling 3 to 5 minute pitch". The final pitch decides the winners, with the demo on the iQOO phone.

## Winners and what impressed (Reskilll blog)

https://reskilll.com/blogs/iqoo-hackathon-2026-grand-finale-winners/

- The Alchemist won with an AI speech-therapy assistant for children.
- ZXRO 77 was runner-up with on-device AI that verifies real-world events from camera and sensor data, working offline with data kept on the phone.
- Tokito placed third with an AR circuit-board companion. Its write-up stressed a "Qwen3 1.7B model offline on the phone's Hexagon NPU".
- **The pattern:** phone sensors, on-device AI with the NPU named, offline operation and privacy, and a human problem told as a story.

## A shortlisted team's deck: Anchor (Bengaluru, 1st runner-up)

https://www.linkedin.com/posts/christopher-joshy_iqoohackathon-iqoo-reskilll-activity-7500456933372510208-QT4S

- The deck was made in Canva (https://canva.link/5o7rsitvrq1xggx), with an idea-submission video on YouTube (https://youtu.be/yVl1-QVONC0). Neither was readable by our tools.
- **Their lessons, quoted:**
  - "A good project isn't enough. People need to understand why they should care."
  - "If your presentation is just 'Feature 1. Feature 2. Oh, and AI.' people switch off. Give them a situation. Make them imagine the problem. Then show them the solution."
  - "Don't present your project like a robot. SHOW THE DEMO."
  - "Research your idea properly. What already exists? What are the weaknesses? Can it actually work? How much battery or memory could it use? How fast and accurate is it? What happens when things go wrong?"
- **Their opening was a story:** a fake "delivery partner has arrived" call, an OTP handed over, and no parcel. It's close to our scam scenario.

## A public 7-slide City Battle deck: Q-Mesh (Chennai, Open Innovation)

https://presenton.ai/community/presentations/482. The deck was AI-generated in Presenton and has 1.3K views.

1. Title: event and track label, product name, a one-line quote ("When the network goes down, people become the network."), team name, and a mock phone screen.
2. The problem and our solution, side by side, with ✕ and ✓ bullets and a one-line kicker.
3. Key features: 8 pillars as an icon grid.
4. System architecture: blocks for phone sensors, on-device AI, the mesh layer, outputs and local SQLite storage.
5. How it works: a 5-step workflow (Detect, Analyze, Share, Locate, Alert).
6. App screens and use cases: 6 phone mock-ups.
7. Closing: impact and roadmap.

## General shortlisting advice (SIH-style guides, the same Indian judging culture)

Sources: slidemodel.com/hackathon-presentation, techsnap.in/hackathons/how-to-win, and the titles of the SIH Reddit and LinkedIn posts.

- "Stop writing essays on your slides. Judges go through hundreds of submissions."
- One idea per slide, with visuals: architecture diagrams, mock-ups and flowcharts.
- Show feasibility: the tech stack, what is already proven, and risks with mitigations.
- Show impact and business viability with numbers.

## What this means for our 7 slides

- Open with a story (a scam call, or a forgotten promise), not a feature list.
- Name the phone hardware we use and say what runs on the device. Judges reward on-device AI. Keep our honest wording: VoiceGuard runs on the phone, "aiming for the NPU".
- Include the architecture diagram and a clear tech-stack strip. The earlier Round 1 asked for "tech stack, architecture and impact" by name.
- Show app screens. Q-Mesh and the winners all showed the phone UI.
- Include feasibility and proof: VoiceGuard numbers, cost per call, risks and fallbacks.
- Keep text light.

## City Battles 2026: who won, and what that means for us

Sources (read Dec 14, 2026):
- the Reskilll results blogs: reskilll.com/blogs/iqoo-hackathon-2026-city-battles-results-winners/ and .../iqoo-hackathon-2026-grand-finale-winners/;
- the iQOO Connect recaps: community.iqoo.com/in/thread/171930 (Chennai) and /173338 (Hyderabad);
- team posts on LinkedIn and Instagram (Just Us, Merge Conflicts, Consent-Cam).

No team deck was public beyond Q-Mesh and the Anchor Canva link above.

- **Format:**
  - Four 30-hour City Battles on the iQOO 15, with 105–128 participants each. "13,000+ applicants" across the country (Team Just Us).
  - Each city had two tracks (Working Professionals and Students) with 3 winners each, so 24 wild cards went to a 48-hour finale (144 people, 28 mentors).
  - The finale alternated phone-only "Red Light" windows with "Green Light" windows when laptops were allowed. The jury included iQOO India CEO Nipun Marya.
- **Builders Cup (us):** the top 15 teams build on the iQOO 16 in a 30-hour finale in Bengaluru, Dec 26–27, with a ₹30 lakh pool.
- **Reskilll's own summary of what won:**
  - "Almost every winning build ran its AI on the phone instead of calling a cloud API."
  - Most kept working offline.
  - Most aimed at a specific group of people.
- **Past winners close to CallSathi:**
  - **Kavach** (Team Smoke Test, Bengaluru Students, 2nd runner-up): spots scam patterns in live conversations and flags risky UPI QR codes and links, with no cloud.
  - **Nazar** (Team One Man, Chennai Professionals, 1st runner-up): on-device scam protection for messages and calls, with a warning before a risky payment.
  - **DailyFlow** (Team Knoxx, Pune Professionals, 2nd runner-up): a private on-device memory layer that captures commitments, requests and deadlines.
  - **EdgePPG** (Team On N On, Hyderabad Students, 2nd runner-up): checks camera heartbeat against deepfakes in eKYC.
- **Implications:**
  - Judges have already seen both halves of our idea, scam checks and a commitments memory, each placing in the top three. What is new in CallSathi:
    - our own model checks whether the **voice itself** is AI-cloned, on live call audio;
    - it works on code-mixed Indian calls;
    - the trust check and the memory are one tool, used before, during and after the call.
  - The deck now says this. Slide 2's third pain point reads "A check that only reads the words can't tell a cloned voice", and the speaker notes make the comparison without naming teams.
  - **Cloud use is our weak spot against this field.** Slide 7 now says what still works with no network: the voice check, the Caller brief and keyword search (FINAL_PLAN section on network loss). Keep the honest wording. Do not claim offline operation (ADR-0003 and ADR-0005).
  - The NPU attempt matters more than we thought. Tokito ran Qwen3 1.7B on the Hexagon NPU and placed third at the finale. If QNN HTP works on the iQOO 16, show it on the On-phone AI screen.

## Reddit and Quora (agent-reach, Dec 14, 2026)

**What we could read:**
- **Reddit:** search worked and returned post bodies and top comments. Opening a thread directly got "blocked by network security", so the comments we have are only the ones the search returned.
- **Quora:** answers need a sign-in. Only search snippets were readable.
- **Shortlisted decks:** no shortlisted iQOO deck was posted on either site. Most iQOO threads are teammate hunts.

**Useful Reddit posts:**
- **r/tamilyapping, "2 days of hard work, working prototype…" (Sep 9, 2026), on the Chennai City Battle.** Shortlisting for the 2026 City Battles included a two-day build: a working Android app tested on a phone, with the source code, APK and documentation submitted before a deadline. The team was not selected, and their GitHub analytics showed zero views. **Lesson:** reviewers may never open the repo, so the deck and the demo video have to carry the idea on their own. If the Builders Cup has a similar Round 2, the README needs a GIF or video at the top.
- **r/hackathon, "Built an Offline AI Vet Assistant for the iQOO Grand Finale 2026. Didn't Win" (Oct 13, 2026).** It was fully offline, ran Qwen3-1.7B on the Snapdragon NPU through Qualcomm GenieX, did 10-language on-device ASR, and had no internet permission. It still didn't place. The author asks whether the problem was compelling enough, or whether it was over-engineered. **Lesson:** on-device technology alone doesn't win. Judges also weigh the problem, the story and the impact. That supports our story-first slides 1–2.
- **r/hackathon, "Applied to tons of hackathons but never got shortlisted" (Mar 2026).** Asks what gets an idea past the PPT round. Only the post body was readable.

**Quora (snippets, mostly about SIH):**
- **Organisers shortlist on:** relevance to the theme; what the idea is and why it is good; its benefits; how you will build it; feasibility.
- **Title slide:** project name, a one-line problem, team name, track, and **member names and roles**.
- **Decks:** one idea and one visual per slide; minimal text; diagrams and screenshots.
- **Trade-offs:** state them openly.
- **Don't invent a problem to fit your solution.**
- **Demo:** record a backup demo video, without voice-over, and narrate it live if the live demo fails.

**Changes for our deck:**
- Add the three member names and roles to slide 1. This is the only gap.
- Everything else is already covered: the story opening, the one-line pitch, screens, architecture, stack, honest limits and cost.
