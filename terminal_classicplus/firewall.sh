#!/bin/bash
# The ufw rules of the Classic+ VPS (ryzom.mepham.uk). Safe to rerun: ufw skips a rule it already has.
# Run as a user with sudo; ssh is open (key-only, fail2ban), everything else not listed here stays closed.
set -euo pipefail
sudo ufw allow 22/tcp comment "ssh"
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
# frontends (fes_mainland_01/02): the game over UDP, and over QUIC
sudo ufw allow 47611:47612/udp comment "Classic+ FES UDP"
sudo ufw allow 42611:42612/udp comment "Classic+ FES QUIC"
# session browsers (sbs_mainland_01/02), TCP on the frontend port + SBSPortOffset (1000): the client joins the
# mainland through them when it goes back to the character selection (reselect_character), and for the Ring
sudo ufw allow 48611:48612/tcp comment "Classic+ session browser (character reselect)"
sudo ufw status
