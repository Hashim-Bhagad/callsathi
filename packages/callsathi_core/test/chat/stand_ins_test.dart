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
  });

  test('amounts and dates are never touched', () {
    for (final s in [
      'Final is 5.2L, will pay tomorrow', '₹5,20,000 by Friday', '4500000 kal tak', 'Rs 9876543210 total', '45k on 21 Dec 2026', //
      'saadhe chaar lakh parso', 'bill 4500 hai', '12/12/2026 ko 3 baje', 'Friday now, and it will be 5.2 lakh', '450000 dena', 'June me 2 crore',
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
