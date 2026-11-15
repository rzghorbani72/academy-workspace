# Load Testing Guide

**Tools:** K6 (Recommended), Apache JMeter, Locust  
**Purpose:** Verify application performance under load, identify bottlenecks  
**Execution:** Part of pre-production verification pipeline

---

## 🚀 Why Load Testing?

### Real-World Scenarios
- **Black Friday / Cyber Monday:** Sudden spike in traffic
- **Marketing Campaign:** New users from ad campaigns
- **API Updates:** Increased API consumption
- **Mobile App Launch:** Thousands of concurrent users

### Performance Baselines to Establish
- **Acceptable Response Time:** < 1s for 95% of requests
- **Error Rate:** < 0.5% under peak load
- **Throughput:** Requests per second the system can handle
- **Concurrency:** Number of simultaneous users supported

---

## 🔧 Setup K6

### Installation

```bash
# macOS
brew install k6

# Ubuntu/Debian
sudo apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys C5AD17C747E3415A3642D57D77C6C491D6AC1D69
echo "deb https://dl.k6.io/deb stable main" | sudo tee /etc/apt/sources.list.d/k6.list
sudo apt-get update
sudo apt-get install k6

# Windows (with Chocolatey)
choco install k6

# Via npm (for CI/CD)
npm install --save-dev k6

# Docker
docker run -v /path/to/loadtests:/scripts grafana/k6:latest run /scripts/basic-load-test.js
```

### Verify Installation
```bash
k6 --version
# k6 v0.46.0
```

---

## 📊 Basic Load Test

### Test Structure

```javascript
import http from 'k6/http';
import { check, sleep } from 'k6';

// Configuration: Virtual Users, Duration, Thresholds
export const options = {
  vus: 10,              // Virtual Users
  duration: '30s',      // Total duration
  thresholds: {
    http_req_duration: ['p(95)<500'], // 95th percentile < 500ms
    http_req_failed: ['rate<0.1'],    // < 0.1% failure rate
  },
};

// Test execution
export default function() {
  // Send HTTP request
  const response = http.get('http://localhost:3000');

  // Verify response
  check(response, {
    'status is 200': (r) => r.status === 200,
    'response time < 1s': (r) => r.timings.duration < 1000,
  });

  // Wait between requests (think time)
  sleep(1);
}
```

### Run Test

```bash
# Run locally
k6 run loadtests/basic-load-test.js

# With custom base URL
k6 run -e BASE_URL=https://api.example.com loadtests/basic-load-test.js

# With custom virtual users
k6 run -u 50 -d 5m loadtests/basic-load-test.js

# Output to file
k6 run --out json=results.json loadtests/basic-load-test.js

# Silent mode (no progress)
k6 run --quiet loadtests/basic-load-test.js
```

---

## 📈 Load Test Patterns

### Pattern 1: Ramp-Up (Gradual Increase)

```javascript
export const options = {
  stages: [
    { duration: '2m', target: 100 },   // Ramp-up to 100 VUs
    { duration: '5m', target: 100 },   // Stay at 100 VUs
    { duration: '2m', target: 200 },   // Ramp-up to 200 VUs
    { duration: '5m', target: 200 },   // Stay at 200 VUs
    { duration: '2m', target: 0 },     // Ramp-down to 0 VUs
  ],
};
```

**Use Case:** Simulating gradual traffic increase through the day

### Pattern 2: Spike Test

```javascript
export const options = {
  stages: [
    { duration: '30s', target: 10 },    // Baseline
    { duration: '10s', target: 500 },   // Sudden spike
    { duration: '1m', target: 500 },    // Sustained spike
    { duration: '30s', target: 10 },    // Back to baseline
  ],
};
```

**Use Case:** Flash sales, viral content, DDoS resilience

### Pattern 3: Soak Test (Endurance)

```javascript
export const options = {
  duration: '1h',          // Run for 1 hour
  vus: 100,               // Constant load
  thresholds: {
    'http_req_duration': ['p(99)<2000'],
    'http_req_failed': ['rate<0.1'],
  },
};
```

**Use Case:** Find memory leaks, connection pool issues

### Pattern 4: Stress Test

```javascript
export const options = {
  stages: [
    { duration: '2m', target: 100 },
    { duration: '2m', target: 200 },
    { duration: '2m', target: 400 },
    { duration: '2m', target: 800 },   // Keep increasing
    { duration: '5m', target: 0 },     // Crash point identification
  ],
};
```

**Use Case:** Find system breaking point, capacity planning

---

## 🎯 Real-World Test Example

### Complete API Load Test

```javascript
import http from 'k6/http';
import { check, group, sleep } from 'k6';

export const options = {
  stages: [
    { duration: '30s', target: 50 },
    { duration: '2m', target: 100 },
    { duration: '2m', target: 100 },
    { duration: '30s', target: 0 },
  ],
  thresholds: {
    'http_req_duration{api:users}': ['p(99)<500'],
    'http_req_duration{api:posts}': ['p(99)<1000'],
    'http_req_failed': ['rate<0.05'],
    'checks': ['rate>0.95'],
  },
};

const BASE_URL = __ENV.BASE_URL || 'http://localhost:3000';

export default function() {
  // Scenario: User registration + content creation
  group('User Registration', () => {
    // Register user
    const registerRes = http.post(
      `${BASE_URL}/api/users`,
      JSON.stringify({
        email: `user${Math.random()}@example.com`,
        password: 'SecurePass123!',
        name: 'Test User',
      }),
      { headers: { 'Content-Type': 'application/json' } }
    );

    check(registerRes, {
      'register: status 201': (r) => r.status === 201,
      'register: has user id': (r) => r.json('id') !== null,
    });
  });

  sleep(1);

  group('Get Users', () => {
    // Get users list
    const usersRes = http.get(`${BASE_URL}/api/users`, {
      tags: { api: 'users' },
    });

    check(usersRes, {
      'users list: status 200': (r) => r.status === 200,
      'users list: has items': (r) => r.json('items').length > 0,
    });
  });

  sleep(1);

  group('Create Post', () => {
    // Create post
    const postRes = http.post(
      `${BASE_URL}/api/posts`,
      JSON.stringify({
        title: 'Load Test Post',
        content: 'This is a test post',
        authorId: 1,
      }),
      { headers: { 'Content-Type': 'application/json' } }
    );

    check(postRes, {
      'create post: status 201': (r) => r.status === 201,
      'create post: has post id': (r) => r.json('id') !== null,
    });
  });

  sleep(2);
}
```

---

## 📊 Understanding Results

### Key Metrics

```
http_req_duration (Request Duration)
├── p(50) = 100ms    - Median (50th percentile)
├── p(95) = 450ms    - 95% of requests faster than this
├── p(99) = 950ms    - 99% of requests faster than this
└── max  = 2000ms    - Maximum duration

http_req_failed (Failure Rate)
├── rate = 2.5%      - 2.5% of requests failed
└── count = 125/5000 - 125 failures out of 5000 requests

vus (Virtual Users)
├── value = 100      - Current VUs
└── max = 100        - Maximum VUs reached
```

### Example Output

```
execution: local
  script: basic-load-test.js
  output: -

scenarios (100.00%) | 1 scenario, 100 max VUs, 2m0s max duration (1m30s included in scenario)

data_received..................: 12 MB   119 kB/s
data_sent.......................: 1.2 MB  12 kB/s
http_req_blocked...............: avg=2.54ms   min=200µs    med=800µs    max=48.6ms
http_req_connecting............: avg=1.52ms   min=0s       med=0s       max=21.3ms
http_req_duration..............: avg=125.2ms  min=100.1ms  med=118.6ms  max=1500.3ms ✓
http_req_failed................: 0.02%   ✓ 1200/1205
http_req_receiving.............: avg=50.1ms   min=20.3ms   med=45.6ms   max=100.5ms
http_req_sending...............: avg=3.2ms    min=1.1ms    med=2.9ms    max=15.3ms
http_req_waiting...............: avg=72ms     min=60ms     med=70ms     max=900ms
iteration_duration.............: avg=1.13s    min=1.10s    med=1.12s    max=2.50s
iterations......................: 1200  11.88/s ✓
vus............................: 100   max=100
vus_max.........................: 100   max=100

✓ = Check passed
✗ = Check failed

✓ Passed Thresholds:
  - http_req_duration: p(99)<1500 .... 950.3ms < 1500ms ✓
  - http_req_failed: rate<0.1 ........ 0.02% < 0.1% ✓
```

### Interpretation

| Metric | Good | Warning | Critical |
|--------|------|---------|----------|
| p(95) response | < 500ms | 500ms-1s | > 1s |
| p(99) response | < 1s | 1s-2s | > 2s |
| Failure rate | < 0.5% | 0.5%-2% | > 2% |
| Error rate | 0% | < 0.5% | > 0.5% |

---

## 🔄 CI/CD Integration

### GitHub Actions

```yaml
name: Load Test

on: [push, pull_request]

jobs:
  load-test:
    runs-on: ubuntu-latest
    
    steps:
      - uses: actions/checkout@v3
      
      - name: Set up Node.js
        uses: actions/setup-node@v3
        with:
          node-version: '18'
      
      - name: Install k6
        run: |
          sudo apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys C5AD17C747E3415A3642D57D77C6C491D6AC1D69
          echo "deb https://dl.k6.io/deb stable main" | sudo tee /etc/apt/sources.list.d/k6.list
          sudo apt-get update
          sudo apt-get install k6
      
      - name: Start server
        run: npm run dev &
        working-directory: ./AdminPanel
      
      - name: Wait for server
        run: sleep 5
      
      - name: Run load test
        run: k6 run loadtests/basic-load-test.js
        working-directory: ./AdminPanel
        env:
          BASE_URL: http://localhost:4000
```

---

## 🏆 Performance Targets

### For AdminPanel (Next.js Frontend)

```
Scenario: 100 concurrent users, 5-minute test

Target Metrics:
- Response time (p95): < 500ms
- Response time (p99): < 1s
- Error rate: < 0.1%
- Throughput: > 1000 req/s

Failure Criteria:
- p99 > 2000ms → FAIL
- Error rate > 1% → FAIL
- Any HTTP 5xx errors → FAIL
```

### Capacity Planning

```
If 100 concurrent users = normal
Then 500 concurrent users = peak load
     1000 concurrent users = disaster scenario

Find breaking point:
- Start at 100 VUs
- Increase by 100 every 5 minutes
- Monitor when first error appears
- Note that response time increases
```

---

## 🛠️ Troubleshooting

### Issue: "Connection refused"

```bash
# Check if server is running
curl http://localhost:4000

# Run server first
npm run dev

# Or use the test's custom URL
k6 run -e BASE_URL=https://your-live-server.com loadtests/basic-load-test.js
```

### Issue: "Too many open files"

```bash
# Increase file descriptor limit
ulimit -n 65535

# Or configure K6
k6 run --tag type=integration loadtests/api-load-test.js
```

### Issue: High memory usage

```bash
# Reduce VUs or duration
k6 run -u 10 -d 30s loadtests/basic-load-test.js

# Or reduce batch size
k6 run --rps 100 loadtests/basic-load-test.js
```

---

## 📚 Best Practices

1. **Test in isolation:** Don't run load tests during production traffic
2. **Use realistic data:** Test with actual data sizes and types
3. **Warm up:** Allow time for JVM, cache warmup
4. **Monitor system:** Watch CPU, memory, network during tests
5. **Repeat tests:** Run multiple times to ensure consistency
6. **Version control:** Keep loadtest scripts in git with code
7. **Document results:** Track performance over time
8. **Progressive testing:** Start small, gradually increase load

---

## 🔗 Resources

- [K6 Documentation](https://k6.io/docs/)
- [HTTP Method Examples](https://k6.io/docs/javascript-api/k6-http/)
- [Thresholds & Checks](https://k6.io/docs/javascript-api/k6-http/check/)
- [Scenarios & Stages](https://k6.io/docs/using-k6/scenarios/)
- [Cloud Execution](https://k6.io/docs/cloud/)

---

## 📋 Checklist

- [ ] K6 installed (`k6 --version`)
- [ ] Loadtest scripts created in `loadtests/`
- [ ] Server running locally
- [ ] Basic load test passes
- [ ] API load test passes
- [ ] CI/CD integration configured
- [ ] Performance baselines documented
- [ ] Team aware of performance targets

---

**Last Updated:** 2026-06-11  
**Maintained By:** Development Team  
**Review Frequency:** Monthly
