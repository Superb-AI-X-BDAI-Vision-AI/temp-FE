import { useEffect, useState } from 'react'
import { API_URL } from '@/shared/api'

const MESSAGES = {
  loading: '백엔드 확인 중...',
  ok: '백엔드 연결됨',
  error: '백엔드에 연결할 수 없음',
}

export function HomePage() {
  const [status, setStatus] = useState<keyof typeof MESSAGES>('loading')

  useEffect(() => {
    const controller = new AbortController()
    fetch(`${API_URL}/health`, { signal: controller.signal })
      .then((res) => setStatus(res.ok ? 'ok' : 'error'))
      .catch(() => {
        if (!controller.signal.aborted) setStatus('error')
      })
    return () => controller.abort()
  }, [])

  return (
    <main className="flex min-h-screen items-center justify-center">
      <p role="status" className="text-xl font-semibold">
        {MESSAGES[status]}
      </p>
    </main>
  )
}
