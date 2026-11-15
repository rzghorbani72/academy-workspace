# Load Testing All Projects - Complete Guide

This guide covers load testing for all three Academy projects: Backend (NestJS), AdminPanel (Next.js), and edusphere (Next.js).

---

## 📋 Quick Summary

| Project | Load Test | Command | Purpose |
|---------|-----------|---------|---------|
| **Backend** | Basic API | `npm run load-test:basic` | Test common endpoints (health, products, courses) |
| **Backend** | Advanced API | `npm run load-test:advanced` | Test auth, CRUD, transactions with realistic scenarios |
| **AdminPanel** | Basic Frontend | `npm run load-test` | Test homepage, dashboard, API health |
| **AdminPanel** | Advanced API | `npm run load-test` | Test API endpoints with user journey |
| **edusphere** | Basic Frontend | `npm run load-test:basic` | Test main pages (courses, pricing, bundles, articles) |
| **edusphere** | User Journey | `npm run load-test:journey` | Test realistic user paths (buyer, reader, returning) |

---

## 🚀 Quick Start (All Projects)

### 1. Install K6 (if not already installed)

```bash
# macOS
brew install k6

# Ubuntu/Debian
sudo apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys C5AD17C747E3415A3642D57D77C6C491D6AC1D69
echo "deb https://dl.k6.io/deb stable main" | sudo tee /etc/apt/sources.list.d/k6.list
sudo apt-get update
sudo apt-get install k6

# Windows
choco install k6
```

### 2. Verify Installation

```bash
k6 --version
# k6 v0.46.0 or higher
```

### 3. Run Tests

#### Backend (Terminal 1)
```bash
cd Backend
npm run dev          # Start server on port 3000

# In another terminal
npm run load-test:basic      # Basic API test
npm run load-test:advanced   # Advanced API test (more realistic)
```

#### AdminPanel (Terminal 2)
```bash
cd AdminPanel
npm run dev          # Start server on port 4000

# In another terminal
npm run load-test    # Frontend + API test
```

#### edusphere (Terminal 3)
```bash
cd edusphere
npm run dev          # Start server on port 5000

# In another terminal
npm run load-test:basic      # Basic frontend test
npm run load-test:journey    # User journey simulation
```

---

## 📊 Backend Load Tests

### Basic API Load Test (`basic-api-load-test.js`)

**Purpose:** Test common read-only API endpoints

**Tests:**
- Health check endpoint
- Get products list
- Get courses list
- Get categories

**Configuration:**
- Ramp-up: 0→20 VUs in 30s
- Main load: 20→50 VUs in 1m30s
- Peak: Hold 50 VUs for 1m
- Ramp-down: 50→0 VUs in 30s
- Total duration: ~3m

**Performance Targets:**
- p95 response: < 300ms
- p99 response: < 1000ms
- Error rate: < 0.1%

**Run:**
```bash
cd Backend
npm run load-test:basic

# Or with custom server URL
k6 run -e BASE_URL=http://your-api.com loadtests/basic-api-load-test.js
```

### Advanced API Load Test (`advanced-api-load-test.js`)

**Purpose:** Test realistic user scenarios including authentication and transactions

**Tests:**
- Public product/course browsing
- User login/authentication
- Transaction operations
- Complete user journey (health → products → detail → categories → profile)

**Configuration:**
- VUs: 30 concurrent users
- Duration: 3 minutes
- Stages: Ramp-up (30s) → Main load (2m) → Ramp-down (30s)

**Performance Targets:**
- Auth endpoints: p95 < 500ms
- Product endpoints: p95 < 300ms
- Transaction endpoints: p95 < 1000ms
- Error rate: < 0.05%

**Run:**
```bash
cd Backend
npm run load-test:advanced

# Or with custom server URL
k6 run -e BASE_URL=http://your-api.com loadtests/advanced-api-load-test.js
```

---

## 📊 AdminPanel Load Tests

### Basic Frontend Load Test (`basic-load-test.js`)

**Purpose:** Test main AdminPanel pages under load

**Tests:**
- Homepage
- Dashboard
- Health check API

**Configuration:**
- Ramp-up: 0→20 VUs in 30s
- Main load: 20→100 VUs in 1m30s
- Peak: Hold 100 VUs for 1m
- Ramp-down: 100→0 VUs in 30s

**Performance Targets:**
- p95 response: < 500ms
- p99 response: < 1500ms
- Error rate: < 0.1%

**Run:**
```bash
cd AdminPanel
npm run load-test:basic

# Or with custom server URL
k6 run -e BASE_URL=https://your-admin.com loadtests/basic-load-test.js
```

### Advanced API Load Test (`api-load-test.js`)

**Purpose:** Test with multiple endpoints and realistic user journeys

**Tests:**
- GET requests (homepage, dashboard, health)
- API endpoints with tags
- Simulated user journey (visit → dashboard → API interaction)

**Configuration:**
- VUs: 50 concurrent users
- Duration: 3 minutes
- RPS: 100 requests per second
- Stages: Ramp-up (30s) → Main (2m) → Ramp-down (30s)

**Performance Targets:**
- Homepage: p95 < 500ms
- Dashboard: p95 < 1000ms
- API: p95 < 300ms
- Check success: > 95%

**Run:**
```bash
cd AdminPanel
npm run load-test

# Or with custom server URL
k6 run -e BASE_URL=https://your-admin.com loadtests/api-load-test.js
```

---

## 📊 edusphere Load Tests

### Basic Frontend Load Test (`basic-frontend-load-test.js`)

**Purpose:** Test main edusphere pages under load

**Tests:**
- Homepage
- Courses listing
- Pricing page
- Bundles page
- Articles page
- Roadmap page

**Configuration:**
- Ramp-up: 0→30 VUs in 30s
- Main load: 30→100 VUs in 2m
- Peak: Hold 100 VUs for 1m
- Ramp-down: 100→0 VUs in 30s

**Performance Targets:**
- p95 response: < 1000ms
- p99 response: < 2000ms
- Error rate: < 0.1%

**Run:**
```bash
cd edusphere
npm run load-test:basic

# Or with custom server URL
k6 run -e BASE_URL=https://your-edusphere.com loadtests/basic-frontend-load-test.js
```

### User Journey Load Test (`user-journey-load-test.js`)

**Purpose:** Simulate realistic user paths through the application

**Scenarios:**
1. **Course Buyer Journey:**
   - Homepage → Courses → Course Detail → Pricing → Checkout

2. **Content Reader Journey:**
   - Homepage → Articles → Bundles → Pricing

3. **Returning User:**
   - Account → Browse Courses → Check Roadmap

**Configuration:**
- VUs: 40 concurrent users
- Duration: 4 minutes
- Stages: Ramp-up (30s) → Main (2m30s) → Peak (1m) → Ramp-down (30s)

**Performance Targets:**
- Static pages: p95 < 500ms
- Dynamic pages: p95 < 1500ms
- Error rate: < 0.1%
- Check success: > 85%

**Run:**
```bash
cd edusphere
npm run load-test:journey

# Or with custom server URL
k6 run -e BASE_URL=https://your-edusphere.com loadtests/user-journey-load-test.js
```

---

## 🔄 Running All Tests in Sequence

```bash
# 1. Start all servers in background
cd Backend && npm run dev &
cd ../AdminPanel && npm run dev &
cd ../edusphere && npm run dev &

# Wait for servers to start
sleep 5

# 2. Run tests sequentially
echo "=== Backend Tests ==="
cd Backend
npm run load-test:basic
npm run load-test:advanced

echo "=== AdminPanel Tests ==="
cd ../AdminPanel
npm run load-test:basic
npm run load-test

echo "=== edusphere Tests ==="
cd ../edusphere
npm run load-test:basic
npm run load-test:journey

echo "✅ All tests complete!"
```

---

## 📊 Understanding Results

### Key Metrics Explained

```
http_req_duration (Response Time)
├── p(50) = median time (50th percentile)
├── p(95) = 95% of requests complete in this time
├── p(99) = 99% of requests complete in this time
└── max  = slowest request

http_req_failed (Errors)
├── rate = percentage of failed requests
└── count = total failures

vus (Virtual Users)
├── value = current concurrent users
└── max = peak concurrent users reached
```

### Example Output Interpretation

```
✓ = Threshold passed (good)
✗ = Threshold failed (problematic)

If you see:
- http_req_duration: p(95)<500ms ✓ → Good response times
- http_req_failed: rate<0.1% ✓ → Low error rate
- checks: rate>0.95 ✓ → High validation success rate
```

---

## 🛠️ Custom Load Tests

### Create Your Own Test

```javascript
// my-custom-test.js
import http from 'k6/http';
import { check, sleep } from 'k6';

export const options = {
  vus: 10,
  duration: '1m',
  thresholds: {
    http_req_duration: ['p(95)<500'],
    http_req_failed: ['rate<0.1'],
  },
};

export default function() {
  const response = http.get('http://localhost:3000/api/your-endpoint');
  
  check(response, {
    'status is 200': (r) => r.status === 200,
    'response time < 500ms': (r) => r.timings.duration < 500,
  });

  sleep(1);
}
```

### Run Custom Test

```bash
k6 run my-custom-test.js

# With custom options
k6 run -u 50 -d 5m my-custom-test.js
```

---

## 🔍 Common Issues & Solutions

### Issue: "Connection refused"
**Solution:** Ensure the project server is running
```bash
npm run dev  # in the project directory
```

### Issue: "Too many open files"
**Solution:** Increase file descriptor limit
```bash
ulimit -n 65535
```

### Issue: High memory usage
**Solution:** Reduce VUs or duration
```bash
k6 run -u 10 -d 30s loadtests/basic-api-load-test.js
```

### Issue: Tests fail on localhost
**Solution:** Use custom URL
```bash
k6 run -e BASE_URL=https://your-server.com loadtests/basic-api-load-test.js
```

---

## 📈 Performance Targets by Project

### Backend (NestJS API)
- Healthy: p95 < 300ms, error rate < 0.5%
- Warning: p95 500-1000ms, error rate 0.5-2%
- Critical: p95 > 1000ms, error rate > 2%

### AdminPanel (Next.js Dashboard)
- Healthy: p95 < 500ms, error rate < 0.5%
- Warning: p95 500-1500ms, error rate 0.5-2%
- Critical: p95 > 1500ms, error rate > 2%

### edusphere (Next.js Frontend)
- Healthy: p95 < 1000ms, error rate < 0.5%
- Warning: p95 1000-2000ms, error rate 0.5-2%
- Critical: p95 > 2000ms, error rate > 2%

---

## 🚀 CI/CD Integration

### GitHub Actions Example

```yaml
name: Load Tests

on: [push, pull_request]

jobs:
  load-test-all:
    runs-on: ubuntu-latest
    
    steps:
      - uses: actions/checkout@v3
      
      - name: Install K6
        run: |
          sudo apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys C5AD17C747E3415A3642D57D77C6C491D6AC1D69
          echo "deb https://dl.k6.io/deb stable main" | sudo tee /etc/apt/sources.list.d/k6.list
          sudo apt-get update
          sudo apt-get install k6
      
      - name: Set up Node.js
        uses: actions/setup-node@v3
        with:
          node-version: '18'
      
      - name: Install dependencies
        run: |
          cd Backend && npm install
          cd ../AdminPanel && npm install
          cd ../edusphere && npm install
      
      - name: Start servers
        run: |
          cd Backend && npm run dev &
          cd ../AdminPanel && npm run dev &
          cd ../edusphere && npm run dev &
          sleep 10
      
      - name: Run Backend load tests
        run: |
          cd Backend
          npm run load-test:basic
          npm run load-test:advanced
      
      - name: Run AdminPanel load tests
        run: |
          cd AdminPanel
          npm run load-test
      
      - name: Run edusphere load tests
        run: |
          cd edusphere
          npm run load-test:basic
          npm run load-test:journey
```

---

## 📚 Resources

- [K6 Official Documentation](https://k6.io/docs/)
- [K6 JavaScript API](https://k6.io/docs/javascript-api/)
- [K6 Scenarios & Stages](https://k6.io/docs/using-k6/scenarios/)
- [K6 Cloud Execution](https://k6.io/docs/cloud/)
- [K6 Best Practices](https://k6.io/docs/testing-guides/)

---

## ✅ Checklist for Full Setup

- [ ] K6 installed on all machines
- [ ] Backend load tests created and tested
- [ ] AdminPanel load tests created and tested
- [ ] edusphere load tests created and tested
- [ ] npm scripts configured in all projects
- [ ] Team trained on running load tests
- [ ] Performance baselines documented
- [ ] CI/CD load test integration planned
- [ ] Regular load testing schedule established (weekly/monthly)
- [ ] Results tracking system in place

---

**Last Updated:** 2026-06-11  
**Maintained By:** Development Team  
**Test Coverage:** All three Academy projects  
**Status:** ✅ Complete & Ready for Use
