import 'package:callsathi_core/chat.dart';
import 'package:test/test.dart';

/// Made-up people and numbers only.
void main() {
  StandIns rules() => StandIns(
    names: ['Amit Shah', 'Priya', 'Rahul Plumber', 'Will Smith', 'Papa', 'Kal Office', 'Neha Joshi', 'Neha Patil', 'राजेश'],
  );
  String hide(String s) => rules().hide(s).text;

  test('names from Contacts, in the ways people type them', () {
    expect(hide('Amit Shah ne bola'), '[Person 1] ne bola');
    expect(hide('amit ko bol dena, priya se le lo'), '[Person 1] ko bol dena, [Person 2] se le lo');
    expect(hide('Amitbhai aur Amit ji'), '[Person 1]bhai aur [Person 1] ji');
    expect(hide('Rahul plumber kal aayega'), '[Person 1] kal aayega');
    expect(hide('Neha ka call aaya, Neha Joshi nahi'), '[Person 1] ka call aaya, [Person 2] nahi', reason: 'two Nehas: not known which');
    expect(hide('राजेश को दे दो'), '[Person 1] को दे दो');
  });

  test('names that are not in Contacts but written as one', () {
    expect(hide('Ramesh bhai se baat karo'), '[Person 1] bhai se baat karo');
    expect(hide('Dr. Mehta at 5'), 'Dr. [Person 1] at 5');
    expect(hide('Chawan bhai ko bolo'), '[Person 1] bhai ko bolo');
    expect(hide('Haan bhai, theek bhai, Thanks sir'), 'Haan bhai, theek bhai, Thanks sir');
  });

  test('everyday words stay', () {
    expect(hide('I will pay kal, office me, papa ko bol'), 'I will pay kal, office me, papa ko bol');
    expect(hide('Will ne bola'), '[Person 1] ne bola');
  });

  test('phone, account, card, ID, code, UPI, e-mail and links', () {
    for (final (text, want) in [
      ('call 98000 00000', 'call [Phone 1]'),
      ('+91 98000-00000 pe', '[Phone 1] pe'),
      ('9800000000', '[Phone 1]'),
      ('022 2654 1234 is the shop', '022 2654 1234 is the shop'.replaceFirst('022 2654 1234', '[Phone 1]')),
      ('acc no 50100123456789 IFSC HDFC0001234', 'acc no [Account 1] IFSC [ID 1]'),
      ('account number: 1234567', 'account number: [Account 1]'),
      ('aadhaar 1234 5678 9012', 'aadhaar [ID 1]'),
      ('card 4111 1111 1111 1111', 'card [ID 1]'),
      ('PAN ABCDE1234F', 'PAN [ID 1]'),
      ('GST 27ABCDE1234F1Z5', 'GST [ID 1]'),
      ('gaadi MH 12 AB 1234', 'gaadi [ID 1]'),
      ('amit@okhdfc pe bhej', '[ID 1] pe bhej'),
      ('mail a.shah@example.com', 'mail [ID 1]'),
      ('OTP is 482913', 'OTP is [Code 1]'),
      ('482913 is your OTP', '[Code 1] is your OTP'),
      ('see https://example.com/x?y=1 ok', 'see [Link 1] ok'),
      ('Mera number 9876543210, call karo', 'Mera number [Phone 1], call karo'),
      ('9876543210, call karo', '[Phone 1], call karo'),
      ('+91 98765 43210, Ravi ka hai', '[Phone 1], Ravi ka hai'),
      ('9876543210,9876543211', '[Phone 1],[Phone 2]'),
      ('Mob.9876543210', 'Mob.[Phone 1]'),
      ('a/c 123456789012, HDFC', 'a/c [Account 1], HDFC'),
      ('mera account 50100234567890, IFSC HDFC0001234', 'mera account [Account 1], IFSC [ID 1]'),
      ('9876543210 rs 500 bhej do', '[Phone 1] rs 500 bhej do'),
      ('9876543210 Rs. 500 bhej do', '[Phone 1] Rs. 500 bhej do'),
      ('123456789012 rs 40,000 bhej dena', '[Account 1] rs 40,000 bhej dena'),
      ('123456789012 Rs. 500 bhej dena', '[Account 1] Rs. 500 bhej dena'),
      ('98765 43210 2 baje call karo', '[Phone 1] 2 baje call karo'),
      ('98765 43210 98765 43211', '[Phone 1] [Phone 2]'),
      ('022 2654 1234, shop number', '[Phone 1], shop number'),
      ('022 2654 1234 5 baje', '[Phone 1] 5 baje'),
      ('+44 7911 123456, London', '[Phone 1], London'),
      ('account 98765432101234 ok', 'account [Account 1] ok'),
      // Every way a phone number is typed.
      ('98765.43210 pe', '[Phone 1] pe'),
      ('98765,43210 pe', '[Phone 1] pe'),
      ('987.654.3210 pe', '[Phone 1] pe'),
      ('+91.98765.43210 pe', '[Phone 1] pe'),
      ('+91-98765-43210', '[Phone 1]'),
      ('(+91) 98765 43210', '([Phone 1]'),
      ('98765 - 43210', '[Phone 1]'),
      ('+91\u00a098765\u00a043210', '[Phone 1]'),
      ('98765\u201343210', '[Phone 1]'),
      ('0091 98765 43210', '[Phone 1]'),
      ('098765 43210', '[Phone 1]'),
      ('9 8 7 6 5 4 3 2 1 0', '[Phone 1]'),
      ('मेरा नंबर ९८७६५ ४३२१० है', 'मेरा नंबर [Phone 1] है'),
      ('माझा नंबर ९८७६५४३२१०, फोन करा', 'माझा नंबर [Phone 1], फोन करा'),
      ('1.9876543210 2.9876543211', '1.[Phone 1] 2.[Phone 2]'),
      ('9876543210.9876543211', '[Phone 1].[Phone 2]'),
      ('9876543210/9876543211', '[Phone 1]/[Phone 2]'),
      ('98765 43210, 98765 43211 aur 98765 43212', '[Phone 1], [Phone 2] aur [Phone 3]'),
      ('wa.me/919876543210', 'wa.me/[Phone 1]'),
      // With money next to it.
      ('500 rs 9876543210 pe bhej do', '500 rs [Phone 1] pe bhej do'),
      ('5000/- rs 98765 43210 ko', '5000/- rs [Phone 1] ko'),
      ('5 lakh rs 123456789012 me daalo', '5 lakh rs [Account 1] me daalo'),
      ('500₹ 9876543210 pe', '500₹ [Phone 1] pe'),
      ('9876543210 ₹500', '[Phone 1] ₹500'),
      ('9876543210 rs bhej do', '[Phone 1] rs bhej do'),
      ('9876543210 rs paanch sau bhejo', '[Phone 1] rs paanch sau bhejo'),
      ('9876543210 k naam pe', '[Phone 1] k naam pe'),
      ('9876543210 5000 bhej do', '[Phone 1] 5000 bhej do'),
      ('98765 43210 5 lakh', '[Phone 1] 5 lakh'),
      ('60000 98765 43210 pe bhejo', '60000 [Phone 1] pe bhejo'),
      ('+971 50 123 4567 500 rs bhej do', '[Phone 1] 500 rs bhej do'),
      ('+971 50 123 4567 rs bhej do', '[Phone 1] rs bhej do'),
      ('+971501234567 rs 500', '[Phone 1] rs 500'),
      // Account numbers in groups, or joined to something.
      ('a/c 5010 0234 5678 90, HDFC', 'a/c [Account 1], HDFC'),
      ('account no 1234 5678 901 500 rs bhejo', 'account no [Account 1] 500 rs bhejo'),
      ('khata 123-456-789-01', 'khata [Account 1]'),
      ('A/c.123456789012.', 'A/c.[Account 1].'),
      ('123456789012,123456789013', '[Account 1],[Account 2]'),
      ('खाता नंबर १२३४५६७८९०१२', 'खाता नंबर [Account 1]'),
      ('ifsc hdfc0001234', 'ifsc [ID 1]'),
      ('Bill no: 45000', 'Bill no: [Account 1]'),
      ('Invoice #45000', 'Invoice #[Account 1]'),
      ('Order id 98765', 'Order id [Account 1]'),
      ('Invoice: INV-2026-45', 'Invoice: [Account 1]'),
      ('Order: ORD-9921', 'Order: [Account 1]'),
      ('PIN no. 4829', 'PIN no. [Code 1]'),
      ('Code: 482913', 'Code: [Code 1]'),
      ('Aapka OTP. 482913', 'Aapka OTP. [Code 1]'),
      ('OTP bhej diya, 482913', 'OTP bhej diya, [Code 1]'),
      ('Code bhej diya, 482913', 'Code bhej diya, [Code 1]'),
    ]) {
      expect(hide(text), want, reason: text);
    }
  });

  test('addresses go, the city stays', () {
    expect(hide('Flat 302, Sunrise Apartments, MG Road, Pune'), '[Address 1], Pune');
    expect(hide('site hai Station Road pe'), 'site hai [Address 1] pe');
    expect(hide('Sector 21 aa jao'), '[Address 1] aa jao');
    expect(hide('Shop no 4, kal tak 5 lakh dena'), '[Address 1], kal tak 5 lakh dena');
    expect(hide('Pune 411001'), 'Pune [Address 1]');
    expect(hide('Pune 411001, Maharashtra'), 'Pune [Address 1], Maharashtra');
  });

  test('an international phone and a grouped local phone next to it are both hidden', () {
    const original = '+44 7700 900123 987 654 3210, pay ₹500 by Friday';
    final r = rules();
    final hidden = r.hide(original);
    expect(hidden.text, '[Phone 1] [Phone 2], pay ₹500 by Friday');
    expect(r.restore(hidden.text), original);
    expect(hidden.originalOf('[Phone 2]'), '987 654 3210');
    expect(hide('+44 12 987 654 3210'), '+44 12 [Phone 1]');
    expect(hide('+44 770 900123 4111 1111 1111 1111'), '[Phone 1] [ID 1]');
  });

  test('amounts and dates are never touched', () {
    for (final s in [
      'Final is 5.2L, will pay tomorrow', '₹5,20,000 by Friday', '4500000 kal tak', 'Rs 9876543210 total', '45k on 21 Dec 2026', //
      'saadhe chaar lakh parso', 'bill 4500 hai', '12/12/2026 ko 3 baje', 'Friday now, and it will be 5.2 lakh', '450000 dena', 'June me 2 crore', //
      '90000 00000 rupees', '9,87,65,43,210 total', '450000000.00 total', '60000-70000 lagega', '65000 - 70000 ke beech', '60000,70000 dono', //
      '500 rs 200 rs 300 rs', '1500, 2500, 3500 aur 4500', 'rate 45.50 per kg, 120 kg', '5000/- advance, 12,500 baaki', '₹1,25,00,000 ka flat', //
      'पाँच लाख, ५०००० आज', '४५,००० रुपये द्या', '50000 anuppunga naalaikku', '25-12-2026 ko 15000', 'account me 5000 daal do', //
      'account me 5000 15-12-2026 ko', 'khata me 45000 rs aaye', '10k 20k 30k', '2 lakh 50 hazaar', 'Rs. 98,765 paid', '6500-7000 per sqft',
      'Bill: 45000 Friday tak', 'Invoice - 45000 by Friday', 'Bill: 45000 rupees', 'Order: 5000 bags', 'Code bhej do, 5000 dunga',
      'Code: 5000 rupees', 'Bill: 5000-6000', 'Bill: Rs45000',
    ]) {
      expect(hide(s), s);
    }
  });

  test('the same detail keeps its Stand-in, and comes back', () {
    final r = rules();
    expect(r.hide('amit 9800000000').text, '[Person 1] [Phone 1]');
    expect(r.hide('Priya and Amit Shah, +91 9800000000').text, '[Person 2] and [Person 1], [Phone 1]');
    expect(r.restore('[Person 1] will call [Person 2]'), 'Amit Shah will call Priya');
    expect(StandIns.isIn(r.restore('[Person 9] came')), isTrue, reason: 'made up by the AI');
  });

  test('a quote copied from the hidden text gives the exact real words', () {
    final h = rules().hide('ok amit ko 5.2L kal Station Road pe dunga');
    expect(h.text, 'ok [Person 1] ko 5.2L kal [Address 1] pe dunga');
    expect(h.originalOf('[Person 1] ko 5.2L kal [Address 1] pe'), 'amit ko 5.2L kal Station Road pe');
    expect(h.originalOf('5.2L kal'), '5.2L kal');
    expect(h.originalOf('something else'), isNull);
  });
}
