"""Exercise the native chat protocol with a real GGUF and an isolated vault."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def frame(data):
    return len(data).to_bytes(4, 'big') + data


def check(core, engine, model, directory):
    vault = str(Path(directory) / 'chat.mars')
    key = os.urandom(32)
    env = dict(MARS_LEARN='1', MARS_LLAMA=engine, MARS_GGUF=model,
               MARS_RAM=str(int(subprocess.check_output(['sysctl', '-n', 'hw.memsize']))))

    def run(args, prompt=''):
        stored = args[0] != 'ask'
        header = ['mars.v2' if prompt else 'mars.v1', '']
        if stored:
            header.append('--vault')
        packet = frame(json.dumps(header + args).encode())
        if stored:
            packet += key
        if prompt:
            packet += frame(prompt.encode())
        proc = subprocess.run([core, '--native'], input=packet, capture_output=True,
                              env=env, timeout=200)
        assert proc.returncode == 0, proc.stderr
        return proc.stdout

    run(['init', vault])
    db = ['db', vault, 'personal']
    run(db + ['open-project'])
    chat = ['chat', vault, 'personal', 'chat-test', 'gguf', 'GGUF-test']
    reply = run(chat, 'I prefer short answers.')
    assert reply.strip() and not reply.strip().endswith(b'[end of text]')
    history = json.loads(run(db + ['timeline', 'chat-test', str(2**63 - 1)]))
    assert [row[1] for row in history] == ['user', 'assistant']
    assert history[1][2] == reply.decode()
    memory = run(db + ['memories'])
    assert b'I prefer short answers.' in memory
    assert run(['ask', 'gguf', 'GGUF-test'], 'Call me Temporary').strip()
    assert run(db + ['memories']) == memory
    env['MARS_LEARN'] = '0'
    assert run(chat + ['--history'], 'Call me Disabled').strip()
    assert run(db + ['memories']) == memory


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir=Path('target').resolve()) as folder:
        check(*sys.argv[1:], folder)
