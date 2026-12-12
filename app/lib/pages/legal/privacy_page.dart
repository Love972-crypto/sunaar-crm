import 'package:flutter/material.dart';

import 'legal_scaffold.dart';

/// Public Privacy Policy at `/privacy`. Starter copy tailored to Anvatrix — a
/// multi-tenant CRM + HRMS for the Indian market. Have it reviewed by a legal
/// professional, and publish the registered entity name/address once company
/// registration is finalised.
class PrivacyPage extends StatelessWidget {
  const PrivacyPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const LegalScaffold(
      title: 'Privacy Policy',
      lastUpdated: 'Version 2.3 · 16 July 2026',
      intro:
          'This Privacy Policy explains how Anvatrix ("Anvatrix", "we", "us" '
          'or "our") collects, uses, shares and protects information when you '
          'use our customer relationship management (CRM) and human resource '
          'management (HRMS) platform, websites and related services (the '
          '"Service"). By using the Service, you agree to the practices '
          'described in this policy.',
      blocks: [
        LegalBlock(
          '1. Who this policy covers',
          paragraphs: [
            'This policy applies to account holders and their team members who '
                'sign in to Anvatrix, and to the people whose information our '
                'customers store in the Service — such as leads, contacts and '
                'employees.',
            'When a customer uploads data about their own contacts or '
                'employees, that customer decides how the data is used and acts '
                'as the data fiduciary (controller). Anvatrix processes that '
                'data on the customer\'s behalf as a data processor.',
          ],
        ),
        LegalBlock(
          '2. Information we collect',
          bullets: [
            'Account & profile: your name, work email, phone, company / '
                'workspace name and password (always stored in hashed form, '
                'never in plain text).',
            'Customer content: the leads, contacts, deals, notes, tasks, HR / '
                'employee records and files you create or upload.',
            'Communications data: call time, direction, duration and phone '
                'number from the office SIM, plus call-recording audio when '
                'your workspace enables recording sync and the phone exposes '
                'a readable recording file. Encrypted background jobs may '
                'continue this synchronization after you close the app.',
            'Billing information: processed by our payments partner Razorpay; '
                'we do not store full card numbers on our servers.',
            'Usage & device data: log data, IP address, browser / device '
                'details and push-notification tokens (Firebase Cloud '
                'Messaging).',
            'Location data: your device GPS coordinates are captured once per '
                'attendance punch (in / out) to verify you are at your assigned '
                'branch. Separately, if your employer enables the optional Field '
                'Movement feature and you give explicit consent, your location is '
                'recorded as a trail for the duration of an approved, on-duty field '
                'trip (see section 12). During that active trip, collection can '
                'continue while the app is in the background or the screen is '
                'locked, with a persistent notification. The app does not track '
                'location when you are off duty or when no trip is active.',
            'Cookies & local storage: used to keep you signed in and to '
                'remember basic preferences.',
          ],
        ),
        LegalBlock(
          '3. How we use information',
          bullets: [
            'To provide, operate and maintain the Service.',
            'To power features such as AI lead scoring, insights and '
                'automations.',
            'To send important notifications, including push notifications.',
            'To process payments and manage your subscription.',
            'To provide customer support and respond to your requests.',
            'To keep the Service secure and prevent fraud or abuse.',
            'To comply with legal obligations.',
            'To improve the Service using aggregated or de-identified data.',
          ],
        ),
        LegalBlock(
          '4. Multi-tenant data isolation',
          paragraphs: [
            'Anvatrix is multi-tenant: many organisations use the same '
                'platform. We isolate each customer\'s data at the database '
                'layer using PostgreSQL Row-Level Security (RLS), so one '
                'customer cannot access another customer\'s data.',
          ],
        ),
        LegalBlock(
          '5. Sub-processors we rely on',
          paragraphs: [
            'We use trusted third parties to run the Service. They process data '
                'on our behalf under appropriate contractual safeguards:',
          ],
          bullets: [
            'Neon — managed PostgreSQL database hosting (data hosted in Singapore).',
            'Cloudflare R2 — file and object storage (call recordings, imports and data exports).',
            'Google Firebase Cloud Messaging — push notifications.',
            'Razorpay — payment processing.',
            'Resend — transactional email delivery.',
            'Meta Platforms — WhatsApp Business messaging and Facebook Lead Ads, for the channels you choose to connect.',
            'MSG91 — SMS and one-time-password (OTP) delivery, where enabled.',
          ],
        ),
        LegalBlock(
          '6. Sharing & disclosure',
          paragraphs: [
            'We do not sell your personal data. We share information only with '
                'the sub-processors above, with your consent, to comply with '
                'applicable law or legal process, or as part of a business '
                'transfer (such as a merger or acquisition), in which case we '
                'will notify you.',
          ],
        ),
        LegalBlock(
          '7. Data retention',
          paragraphs: [
            'We keep your information while your account is active and for as '
                'long as needed to provide the Service or to meet legal, '
                'accounting or reporting requirements. When you delete your '
                'account, we delete or de-identify your data within a '
                'reasonable period, subject to routine backups and any legal '
                'holds.',
          ],
        ),
        LegalBlock(
          '8. Your rights (Digital Personal Data Protection Act, 2023)',
          paragraphs: [
            'Subject to applicable law, you may have the right to access, '
                'correct, complete, update or erase your personal data, and to '
                'raise a grievance. To exercise these rights, contact us using '
                'the details below.',
            'If your data is held in the Service by one of our customers (for '
                'example, because you are their lead or employee), please '
                'direct your request to that customer, who is the data '
                'fiduciary for that data.',
          ],
        ),
        LegalBlock(
          '9. Security',
          paragraphs: [
            'We apply technical and organisational measures to protect your '
                'data, including encryption in transit and at rest and '
                'role-based access controls. See our Security page for more. No '
                'method of transmission or storage is completely secure, so we '
                'cannot guarantee absolute security.',
          ],
        ),
        LegalBlock(
          '10. Children',
          paragraphs: [
            'The Service is built for businesses and is not directed to '
                'children. You must be at least 18 years old to use Anvatrix.',
          ],
        ),
        LegalBlock(
          '11. Google account data (Google Sheets & Drive)',
          paragraphs: [
            'Anvatrix lets you connect a Google account to sync leads from your '
                'Google Sheets into the CRM. This connection is optional, is made '
                'only when you choose to connect it, and can be disconnected at '
                'any time.',
            'When you connect Google, with your permission we access: (a) the rows '
                'and column values of the spreadsheet you choose (read-only, via the '
                'Google Sheets API) so new rows can be imported into your CRM as '
                'leads; and (b) only the individual spreadsheet you select through '
                'Google\'s own file picker (the per-file "drive.file" scope) — we '
                'never see or list the other files in your Google Drive. If you '
                'later turn on status write-back, we also write CRM status into a '
                'few reserved columns of that one chosen sheet.',
          ],
          bullets: [
            'We use this Google data only to provide the sheet-sync feature you '
                'enabled — letting you choose a spreadsheet with Google\'s picker, '
                'and importing the rows you select as leads. We do not use it for '
                'advertising or to build advertising profiles.',
            'We store the lead data you import and a one-way hash of each '
                'imported row (to prevent duplicates). We never receive a listing '
                'of your Google Drive — only the single file you pick. Your Google '
                'OAuth tokens are encrypted at rest (AES-256-GCM).',
            'We do not sell your Google data or share it with third parties, and '
                'we do not use it to develop, improve or train generalised / '
                'non-personalised AI or machine-learning models.',
            'Anvatrix\'s use and transfer of information received from Google '
                'APIs to any other app will adhere to the Google API Services '
                'User Data Policy, including the Limited Use requirements.',
            'You can revoke our access at any time by disconnecting Google inside '
                'Anvatrix, or from your Google Account at myaccount.google.com → '
                'Security → Third-party access.',
          ],
        ),
        LegalBlock(
          '12. Employee field-movement (live location) tracking',
          paragraphs: [
            'Some employers who use Anvatrix enable an optional Field Movement '
                'feature for branch-based employees who leave their branch for '
                'approved, on-duty field work (for example a client visit, bank run '
                'or site inspection). Where your employer enables it, and only after '
                'you give explicit consent, Anvatrix records your device location as '
                'a breadcrumb trail for the duration of that one approved trip so '
                'your employer can confirm the visit. Your employer is the data '
                'fiduciary for this data; Anvatrix processes it on their behalf.',
          ],
          bullets: [
            'Consent-first: tracking never begins until you explicitly agree, and '
                'you can withdraw consent at any time from the app — withdrawing it '
                'immediately stops collection and ends the active trip.',
            'On-duty and time-bound: location is recorded ONLY while you are '
                'punched in and have started an approved movement. It stops the '
                'moment you complete the trip, your attendance closes, or you '
                'withdraw consent — never when you are off duty, on leave, or '
                'outside an approved trip.',
            'Visible active-trip background collection: while a trip is active '
                'your phone shows a persistent "Field movement in progress" '
                'notification, and collection can continue when the app is '
                'backgrounded or the screen is locked. Depending on Android '
                'permission and device rules, a reboot may require you to tap a '
                'notification to resume. The app does not access your location '
                'when no approved trip is running.',
            'What is recorded: GPS coordinates (latitude / longitude), accuracy, '
                'speed and timestamps along the trip, and your distance from the '
                'branch. This is precise-location data and is treated as sensitive.',
            'Who can see it: only the managers / administrators within your own '
                'organisation (restricted to your branch) and you. Other '
                'organisations on the platform can never see it (multi-tenant '
                'isolation).',
            'Retention: the raw location points for a trip are automatically '
                'deleted after your employer\'s retention window (180 days by '
                'default); only summary information such as distance and duration '
                'may be kept longer.',
            'Your control: you can view your own trips and trails in the app and '
                'withdraw consent at any time. To raise a concern, contact your '
                'employer (the data fiduciary) or our Grievance Officer below.',
          ],
        ),
        LegalBlock(
          '13. Changes to this policy',
          paragraphs: [
            'We may update this Privacy Policy from time to time. If we make '
                'material changes, we will notify you through the Service or by '
                'email. Your continued use of the Service after an update means '
                'you accept the revised policy.',
          ],
        ),
        LegalBlock(
          '14. Contact us & Grievance Officer',
          paragraphs: [
            'For privacy questions, to exercise your rights, or to raise a '
                'grievance, email our Grievance Officer at '
                'admin@anvatrix.org. See our Grievance Redressal page for '
                'how we handle complaints and our response timelines.',
            'Anvatrix is currently completing its company registration in '
                'India; the registered entity name and address will be '
                'published here once registration is finalised.',
          ],
        ),
      ],
      // ── हिंदी (Hindi) — DPDP §10.11. Toggle the "हिंदी" pill to read this. ──
      titleHi: 'गोपनीयता नीति',
      lastUpdatedHi: 'संस्करण 2.3 · 16 जुलाई 2026',
      introHi:
          'यह गोपनीयता नीति बताती है कि Anvatrix ("Anvatrix", "हम", "हमें" या '
          '"हमारा") हमारे कस्टमर रिलेशनशिप मैनेजमेंट (CRM) और ह्यूमन रिसोर्स '
          'मैनेजमेंट (HRMS) प्लेटफ़ॉर्म, वेबसाइटों और संबंधित सेवाओं ("सेवा") का '
          'उपयोग करते समय आपकी जानकारी को कैसे एकत्र, उपयोग, साझा और सुरक्षित '
          'करता है। सेवा का उपयोग करके, आप इस नीति में बताई गई प्रथाओं से सहमत '
          'होते हैं।',
      blocksHi: [
        LegalBlock(
          '1. यह नीति किस पर लागू होती है',
          paragraphs: [
            'यह नीति उन खाताधारकों और उनकी टीम के सदस्यों पर लागू होती है जो '
                'Anvatrix में साइन इन करते हैं, और उन लोगों पर भी जिनकी जानकारी '
                'हमारे ग्राहक सेवा में संग्रहीत करते हैं — जैसे लीड, संपर्क और '
                'कर्मचारी।',
            'जब कोई ग्राहक अपने संपर्कों या कर्मचारियों का डेटा अपलोड करता है, तो '
                'वह ग्राहक यह तय करता है कि डेटा का उपयोग कैसे होगा और वह डेटा '
                'फ़िड्यूशियरी (न्यासी / नियंत्रक) के रूप में कार्य करता है। '
                'Anvatrix उस डेटा को ग्राहक की ओर से एक डेटा प्रोसेसर के रूप में '
                'संसाधित करता है।',
          ],
        ),
        LegalBlock(
          '2. हम कौन-सी जानकारी एकत्र करते हैं',
          bullets: [
            'खाता और प्रोफ़ाइल: आपका नाम, कार्य ईमेल, फ़ोन, कंपनी / वर्कस्पेस का '
                'नाम और पासवर्ड (हमेशा हैश किए हुए रूप में संग्रहीत, कभी भी सादे '
                'टेक्स्ट में नहीं)।',
            'ग्राहक सामग्री: आपके द्वारा बनाई या अपलोड की गई लीड, संपर्क, डील, '
                'नोट्स, कार्य, HR / कर्मचारी रिकॉर्ड और फ़ाइलें।',
            'संचार डेटा: ऑफिस SIM से कॉल का समय, दिशा, अवधि और फ़ोन नंबर, तथा '
                'जब आपके वर्कस्पेस में रिकॉर्डिंग सिंक सक्षम हो और फ़ोन पढ़ने योग्य '
                'फ़ाइल उपलब्ध कराए तब कॉल-रिकॉर्डिंग ऑडियो। ऐप बंद करने के बाद भी '
                'एन्क्रिप्टेड बैकग्राउंड जॉब यह सिंक जारी रख सकते हैं।',
            'बिलिंग जानकारी: हमारे भुगतान साझेदार Razorpay द्वारा संसाधित; हम '
                'अपने सर्वर पर पूरे कार्ड नंबर संग्रहीत नहीं करते।',
            'उपयोग और डिवाइस डेटा: लॉग डेटा, IP पता, ब्राउज़र / डिवाइस विवरण और '
                'पुश-नोटिफ़िकेशन टोकन (Firebase Cloud Messaging)।',
            'स्थान (लोकेशन) डेटा: आपके डिवाइस के GPS निर्देशांक हर अटेंडेंस पंच '
                '(इन / आउट) पर एक बार लिए जाते हैं ताकि यह सत्यापित हो सके कि आप '
                'अपनी निर्धारित शाखा पर हैं। इसके अलावा, यदि आपका नियोक्ता वैकल्पिक '
                'फ़ील्ड मूवमेंट सुविधा सक्षम करता है और आप स्पष्ट सहमति देते हैं, तो '
                'किसी स्वीकृत, ड्यूटी-पर फ़ील्ड ट्रिप की अवधि तक आपके स्थान को एक '
                'ट्रेल के रूप में रिकॉर्ड किया जाता है (धारा 12 देखें)। उस सक्रिय '
                'ट्रिप के दौरान ऐप बैकग्राउंड में हो या स्क्रीन लॉक हो, तब भी स्थायी '
                'नोटिफ़िकेशन के साथ संग्रह जारी रह सकता है। ड्यूटी से बाहर या कोई '
                'ट्रिप सक्रिय न होने पर ऐप आपके स्थान को ट्रैक नहीं करता।',
            'कुकीज़ और लोकल स्टोरेज: आपको साइन-इन रखने और बुनियादी प्राथमिकताएँ '
                'याद रखने के लिए उपयोग किए जाते हैं।',
          ],
        ),
        LegalBlock(
          '3. हम जानकारी का उपयोग कैसे करते हैं',
          bullets: [
            'सेवा प्रदान करने, संचालित करने और बनाए रखने के लिए।',
            'AI लीड स्कोरिंग, इनसाइट्स और ऑटोमेशन जैसी सुविधाओं को चलाने के लिए।',
            'महत्वपूर्ण सूचनाएँ भेजने के लिए, जिनमें पुश नोटिफ़िकेशन शामिल हैं।',
            'भुगतान संसाधित करने और आपकी सदस्यता प्रबंधित करने के लिए।',
            'ग्राहक सहायता प्रदान करने और आपके अनुरोधों का उत्तर देने के लिए।',
            'सेवा को सुरक्षित रखने और धोखाधड़ी या दुरुपयोग को रोकने के लिए।',
            'कानूनी दायित्वों का पालन करने के लिए।',
            'एकत्रित या पहचान-रहित डेटा का उपयोग करके सेवा को बेहतर बनाने के लिए।',
          ],
        ),
        LegalBlock(
          '4. मल्टी-टेनेंट डेटा पृथक्करण',
          paragraphs: [
            'Anvatrix मल्टी-टेनेंट है: कई संगठन एक ही प्लेटफ़ॉर्म का उपयोग करते '
                'हैं। हम प्रत्येक ग्राहक के डेटा को डेटाबेस स्तर पर PostgreSQL '
                'Row-Level Security (RLS) के माध्यम से अलग रखते हैं, ताकि एक '
                'ग्राहक दूसरे ग्राहक के डेटा तक न पहुँच सके।',
          ],
        ),
        LegalBlock(
          '5. हमारे सब-प्रोसेसर',
          paragraphs: [
            'हम सेवा चलाने के लिए विश्वसनीय तृतीय पक्षों का उपयोग करते हैं। वे '
                'उचित अनुबंधीय सुरक्षा उपायों के तहत हमारी ओर से डेटा संसाधित करते '
                'हैं:',
          ],
          bullets: [
            'Neon — मैनेज्ड PostgreSQL डेटाबेस होस्टिंग (डेटा सिंगापुर में होस्ट किया जाता है)।',
            'Cloudflare R2 — फ़ाइल और ऑब्जेक्ट स्टोरेज (कॉल रिकॉर्डिंग, इम्पोर्ट और डेटा एक्सपोर्ट)।',
            'Google Firebase Cloud Messaging — पुश नोटिफ़िकेशन।',
            'Razorpay — भुगतान प्रोसेसिंग।',
            'Resend — ट्रांज़ैक्शनल ईमेल डिलीवरी।',
            'Meta Platforms — आपके द्वारा जोड़े गए चैनलों के लिए WhatsApp Business मैसेजिंग और Facebook Lead Ads।',
            'MSG91 — SMS और वन-टाइम-पासवर्ड (OTP) डिलीवरी, जहाँ सक्षम हो।',
          ],
        ),
        LegalBlock(
          '6. साझा करना और प्रकटीकरण',
          paragraphs: [
            'हम आपका व्यक्तिगत डेटा नहीं बेचते। हम जानकारी केवल ऊपर बताए गए '
                'सब-प्रोसेसर के साथ, आपकी सहमति से, लागू कानून या कानूनी प्रक्रिया '
                'का पालन करने के लिए, या किसी व्यावसायिक हस्तांतरण (जैसे विलय या '
                'अधिग्रहण) के हिस्से के रूप में साझा करते हैं, जिस स्थिति में हम '
                'आपको सूचित करेंगे।',
          ],
        ),
        LegalBlock(
          '7. डेटा प्रतिधारण (कितने समय तक रखा जाता है)',
          paragraphs: [
            'जब तक आपका खाता सक्रिय है और जब तक सेवा प्रदान करने या कानूनी, '
                'लेखांकन या रिपोर्टिंग आवश्यकताओं को पूरा करने के लिए आवश्यक हो, '
                'हम आपकी जानकारी रखते हैं। जब आप अपना खाता हटाते हैं, तो हम उचित '
                'अवधि के भीतर आपका डेटा हटा देते हैं या उसकी पहचान मिटा देते हैं, '
                'जो नियमित बैकअप और किसी भी कानूनी रोक के अधीन है।',
          ],
        ),
        LegalBlock(
          '8. आपके अधिकार (डिजिटल पर्सनल डेटा प्रोटेक्शन अधिनियम, 2023)',
          paragraphs: [
            'लागू कानून के अधीन, आपके पास अपने व्यक्तिगत डेटा को देखने, सही करने, '
                'पूरा करने, अपडेट करने या मिटाने, और शिकायत दर्ज करने का अधिकार हो '
                'सकता है। इन अधिकारों का उपयोग करने के लिए, नीचे दिए गए विवरण के '
                'माध्यम से हमसे संपर्क करें।',
            'यदि आपका डेटा सेवा में हमारे किसी ग्राहक द्वारा रखा गया है (उदाहरण के '
                'लिए, क्योंकि आप उनकी लीड या कर्मचारी हैं), तो कृपया अपना अनुरोध उस '
                'ग्राहक को भेजें, जो उस डेटा के लिए डेटा फ़िड्यूशियरी (न्यासी) है।',
          ],
        ),
        LegalBlock(
          '9. सुरक्षा',
          paragraphs: [
            'हम आपके डेटा की सुरक्षा के लिए तकनीकी और संगठनात्मक उपाय लागू करते '
                'हैं, जिनमें भेजे जाते समय और संग्रहीत होते समय (in transit और at '
                'rest) एन्क्रिप्शन तथा भूमिका-आधारित (role-based) एक्सेस नियंत्रण '
                'शामिल हैं। अधिक जानकारी के लिए हमारा सुरक्षा (Security) पृष्ठ '
                'देखें। संचरण या भंडारण का कोई भी तरीका पूरी तरह सुरक्षित नहीं '
                'होता, इसलिए हम पूर्ण सुरक्षा की गारंटी नहीं दे सकते।',
          ],
        ),
        LegalBlock(
          '10. बच्चे',
          paragraphs: [
            'यह सेवा व्यवसायों के लिए बनाई गई है और बच्चों के लिए निर्देशित नहीं '
                'है। Anvatrix का उपयोग करने के लिए आपकी आयु कम से कम 18 वर्ष होनी '
                'चाहिए।',
          ],
        ),
        LegalBlock(
          '11. Google खाता डेटा (Google Sheets और Drive)',
          paragraphs: [
            'Anvatrix आपको अपने Google Sheets से लीड को CRM में सिंक करने के लिए '
                'एक Google खाता जोड़ने की सुविधा देता है। यह कनेक्शन वैकल्पिक है, '
                'केवल तभी बनता है जब आप इसे जोड़ना चुनते हैं, और इसे किसी भी समय '
                'डिस्कनेक्ट किया जा सकता है।',
            'जब आप Google जोड़ते हैं, तो आपकी अनुमति से हम एक्सेस करते हैं: (क) '
                'आपके द्वारा चुनी गई स्प्रेडशीट की पंक्तियाँ और कॉलम मान (केवल-पढ़ने '
                'योग्य, Google Sheets API के माध्यम से) ताकि नई पंक्तियाँ आपके CRM '
                'में लीड के रूप में आयात हो सकें; और (ख) केवल वही एक स्प्रेडशीट जो आप '
                'Google के अपने फ़ाइल-पिकर से चुनते हैं (प्रति-फ़ाइल "drive.file" '
                'स्कोप) — हम आपके Google Drive की बाक़ी फ़ाइलें न देखते हैं, न उनकी '
                'सूची बनाते हैं। यदि आप बाद में स्टेटस राइट-बैक चालू करते हैं, तो हम '
                'उसी एक चुनी हुई शीट के कुछ आरक्षित कॉलम में CRM स्टेटस भी लिखते हैं।',
          ],
          bullets: [
            'हम इस Google डेटा का उपयोग केवल आपके द्वारा सक्षम की गई शीट-सिंक '
                'सुविधा प्रदान करने के लिए करते हैं — आपको Google के पिकर से शीट '
                'चुनने देने और आपके द्वारा चुनी गई पंक्तियों को लीड के रूप में आयात '
                'करने के लिए। हम इसे विज्ञापन या विज्ञापन प्रोफ़ाइल बनाने के लिए '
                'उपयोग नहीं करते।',
            'हम आयात किए गए लीड डेटा और प्रत्येक आयातित पंक्ति का एकतरफ़ा हैश '
                '(डुप्लिकेट रोकने के लिए) संग्रहीत करते हैं। हमें आपके Google Drive '
                'की कोई सूची नहीं मिलती — केवल वही एक फ़ाइल जो आप चुनते हैं। आपके '
                'Google OAuth टोकन एन्क्रिप्टेड रूप में संग्रहीत होते हैं (AES-256-GCM)।',
            'हम आपका Google डेटा न बेचते हैं और न तृतीय पक्षों के साथ साझा करते '
                'हैं, और इसका उपयोग सामान्यीकृत / गैर-व्यक्तिगत AI या मशीन-लर्निंग '
                'मॉडल विकसित करने, सुधारने या प्रशिक्षित करने के लिए नहीं करते।',
            'Google API से प्राप्त जानकारी का Anvatrix द्वारा उपयोग और किसी अन्य '
                'ऐप को हस्तांतरण Google API Services User Data Policy का पालन करेगा, '
                'जिसमें Limited Use (सीमित उपयोग) आवश्यकताएँ शामिल हैं।',
            'आप किसी भी समय Anvatrix के भीतर Google डिस्कनेक्ट करके, या अपने Google '
                'खाते में myaccount.google.com → Security → Third-party access से '
                'हमारी पहुँच रद्द कर सकते हैं।',
          ],
        ),
        LegalBlock(
          '12. कर्मचारी फ़ील्ड-मूवमेंट (लाइव लोकेशन) ट्रैकिंग',
          paragraphs: [
            'Anvatrix का उपयोग करने वाले कुछ नियोक्ता उन शाखा-आधारित कर्मचारियों के '
                'लिए एक वैकल्पिक फ़ील्ड मूवमेंट सुविधा सक्षम करते हैं जो स्वीकृत, '
                'ड्यूटी-पर फ़ील्ड कार्य (जैसे क्लाइंट विज़िट, बैंक कार्य या साइट '
                'निरीक्षण) के लिए अपनी शाखा से बाहर जाते हैं। जहाँ आपका नियोक्ता इसे '
                'सक्षम करता है, और केवल आपकी स्पष्ट सहमति के बाद, Anvatrix उस एक '
                'स्वीकृत ट्रिप की अवधि तक आपके डिवाइस के स्थान को एक ट्रेल के रूप में '
                'रिकॉर्ड करता है ताकि आपका नियोक्ता विज़िट की पुष्टि कर सके। इस डेटा '
                'के लिए आपका नियोक्ता डेटा फ़िड्यूशियरी (न्यासी) है; Anvatrix उसकी ओर '
                'से इसे संसाधित करता है।',
          ],
          bullets: [
            'सहमति-पहले: ट्रैकिंग तब तक शुरू नहीं होती जब तक आप स्पष्ट रूप से सहमत न '
                'हों, और आप किसी भी समय ऐप से सहमति वापस ले सकते हैं — वापस लेते ही '
                'संग्रह तुरंत रुक जाता है और सक्रिय ट्रिप समाप्त हो जाती है।',
            'ड्यूटी-पर और समय-सीमित: स्थान केवल तभी रिकॉर्ड होता है जब आप पंच-इन हैं '
                'और आपने एक स्वीकृत मूवमेंट शुरू किया है। ट्रिप पूरी करते ही, आपकी '
                'अटेंडेंस बंद होते ही, या सहमति वापस लेते ही यह रुक जाता है — कभी भी '
                'ड्यूटी से बाहर, छुट्टी पर, या स्वीकृत ट्रिप के बाहर नहीं।',
            'दृश्यमान सक्रिय-ट्रिप बैकग्राउंड संग्रह: ट्रिप सक्रिय रहते हुए आपका फ़ोन '
                'एक स्थायी "Field movement in progress" नोटिफ़िकेशन दिखाता है और ऐप '
                'बैकग्राउंड में हो या स्क्रीन लॉक हो तब भी संग्रह जारी रह सकता है। '
                'Android की अनुमति और डिवाइस नियमों के अनुसार रीबूट के बाद दोबारा शुरू '
                'करने के लिए नोटिफ़िकेशन टैप करना पड़ सकता है। कोई स्वीकृत ट्रिप न '
                'चल रही हो तब ऐप आपके स्थान तक नहीं पहुँचता।',
            'क्या रिकॉर्ड होता है: ट्रिप के दौरान GPS निर्देशांक (अक्षांश / देशांतर), '
                'सटीकता, गति और टाइमस्टैम्प, तथा शाखा से आपकी दूरी। यह सटीक-स्थान डेटा '
                'है और इसे संवेदनशील माना जाता है।',
            'कौन देख सकता है: केवल आपके अपने संगठन के भीतर के प्रबंधक / एडमिन (आपकी '
                'शाखा तक सीमित) और आप स्वयं। प्लेटफ़ॉर्म पर अन्य संगठन इसे कभी नहीं देख '
                'सकते (मल्टी-टेनेंट पृथक्करण)।',
            'प्रतिधारण: किसी ट्रिप के कच्चे (raw) लोकेशन पॉइंट आपके नियोक्ता की '
                'प्रतिधारण अवधि (डिफ़ॉल्ट रूप से 180 दिन) के बाद स्वतः हटा दिए जाते '
                'हैं; केवल दूरी और अवधि जैसी सारांश जानकारी अधिक समय तक रखी जा सकती है।',
            'आपका नियंत्रण: आप ऐप में अपनी ट्रिप और ट्रेल देख सकते हैं और किसी भी समय '
                'सहमति वापस ले सकते हैं। कोई चिंता उठाने के लिए, अपने नियोक्ता (डेटा '
                'फ़िड्यूशियरी) या नीचे दिए गए हमारे शिकायत अधिकारी से संपर्क करें।',
          ],
        ),
        LegalBlock(
          '13. इस नीति में बदलाव',
          paragraphs: [
            'हम समय-समय पर इस गोपनीयता नीति को अपडेट कर सकते हैं। यदि हम '
                'महत्वपूर्ण बदलाव करते हैं, तो हम आपको सेवा के माध्यम से या ईमेल '
                'द्वारा सूचित करेंगे। अपडेट के बाद सेवा का उपयोग जारी रखने का अर्थ '
                'है कि आप संशोधित नीति को स्वीकार करते हैं।',
          ],
        ),
        LegalBlock(
          '14. हमसे संपर्क करें और शिकायत अधिकारी',
          paragraphs: [
            'गोपनीयता संबंधी प्रश्नों के लिए, अपने अधिकारों का उपयोग करने के लिए, '
                'या शिकायत दर्ज करने के लिए, हमारे शिकायत अधिकारी को '
                'admin@anvatrix.org पर ईमेल करें। हम शिकायतों को कैसे संभालते हैं '
                'और हमारी प्रतिक्रिया समय-सीमा जानने के लिए हमारा शिकायत निवारण '
                '(Grievance Redressal) पृष्ठ देखें।',
            'Anvatrix वर्तमान में भारत में अपनी कंपनी पंजीकरण पूरी कर रहा है; '
                'पंजीकरण अंतिम होने पर पंजीकृत इकाई का नाम और पता यहाँ प्रकाशित '
                'किया जाएगा।',
          ],
        ),
      ],
    );
  }
}
