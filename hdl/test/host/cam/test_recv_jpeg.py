import struct
import unittest

import recv_jpeg


class RecvJpegTests(unittest.TestCase):
    def test_reordered_duplicate_packets(self):
        frame = recv_jpeg.Frame()
        frame.add(2, True, b'ghi')
        frame.add(0, False, b'abc')
        self.assertFalse(frame.complete())
        self.assertIn('1 known missing', frame.loss())
        frame.add(0, False, b'abc')
        frame.add(1, False, b'def')
        self.assertTrue(frame.complete())
        self.assertEqual(frame.jpeg(), b'abcdefghi')
        with self.assertRaises(ValueError):
            frame.add(0, False, b'xyz')
        with self.assertRaises(ValueError):
            frame.add(3, True, b'jkl')

    def test_packet_validation(self):
        packet = struct.pack('!BBHHH', 0x4a, 1, 0xffff, 12, 3) + b'abc'
        self.assertEqual(recv_jpeg.parse_packet(packet), (0xffff, 12, True, b'abc'))
        for invalid in (packet[:-1], b'', bytes([0]) + packet[1:], packet[:1] + bytes([2]) + packet[2:]):
            with self.assertRaises(ValueError):
                recv_jpeg.parse_packet(invalid)


if __name__ == '__main__':
    unittest.main()
